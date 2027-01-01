package kernel

import "kernel:arch"

// =============================================================================
// Shared memory for IPC. A region is a set of physical pages plus a count of
// the tasks that map it. Each task maps it at its own next free spot in its
// IPC area (USER_IPC_BASE..USER_IPC_END). Closing it, or the task ending,
// unmaps it and drops the count; at 0 the pages go back to the pool. So no
// task can ever be left with a mapping to freed pages.
// =============================================================================

Shm_Region :: struct {
	pages: []uintptr, // physical addresses, in order (kernel heap)
	refs:  int,       // how many tasks map it
}

// One region as one task sees it.
Shm_Map :: struct {
	region: ^Shm_Region, // nil = this slot is free
	addr:   uintptr,     // where it starts in that task's address space
}
SHM_MAX :: 8 // regions a task can have mapped at once

// A region offered to a task, waiting for it to accept. The offer holds a use
// of the region (refs + 1), so it stays alive even if the offerer closes it
// or ends before the receiver accepts.
Shm_Offer :: struct {
	from:   u64,         // the offerer's pid
	region: ^Shm_Region, // nil = this slot is free
}
OFFER_MAX :: 4 // offers a task can have pending

// shm_create(size): a new region of `size` bytes (rounded up to pages), zeroed,
// mapped at the caller's next free spot. The caller is its first user (refs 1).
sys_shm_create :: proc "contextless" (size: u64) -> u64 {
	context = kernel_context()
	t := tasks[current]
	if t.table == &arch.level1 { return SYS_ERROR } // programs only
	slot, ok := free_shm_slot(t)
	if !ok { return SYS_ERROR } // SHM_MAX regions mapped already
	if t.ipc_next == 0 { t.ipc_next = USER_IPC_BASE }
	if size == 0 || size > u64(USER_IPC_END - t.ipc_next) { return SYS_ERROR }
	n := int((size + PAGE_SIZE - 1) / PAGE_SIZE)
	region := new(Shm_Region)
	region.pages = make([]uintptr, n)
	region.refs = 1
	start := t.ipc_next
	for i in 0 ..< n {
		page := map_page(t.table, start + uintptr(i) * PAGE_SIZE, USER_DATA)
		if page == 0 { // out of pages: undo what was mapped
			for j in 0 ..< i {
				unmap_page(t.table, start + uintptr(j) * PAGE_SIZE)
				page_free(region.pages[j])
			}
			delete(region.pages)
			free(region)
			return SYS_ERROR
		}
		region.pages[i] = page
	}
	arch.sync_table()
	t.ipc_next = start + uintptr(n) * PAGE_SIZE
	slot^ = {region, start}
	return u64(start)
}

// shm_close(addr): unmap the caller's region that starts at addr.
sys_shm_close :: proc "contextless" (addr: u64) -> u64 {
	context = kernel_context()
	t := tasks[current]
	for &m in t.shm {
		if m.region != nil && m.addr == uintptr(addr) {
			shm_unmap(t, &m)
			return 0
		}
	}
	return SYS_ERROR
}

// When a task ends: close everything it still has mapped, BEFORE its address
// space is freed (address_space_free would otherwise free shared pages).
shm_close_all :: proc(t: ^Task) {
	for &m in t.shm {
		if m.region != nil { shm_unmap(t, &m) }
	}
}

// Unmap one region from one task and drop its count; free it at 0.
shm_unmap :: proc(t: ^Task, m: ^Shm_Map) {
	r := m.region
	for i in 0 ..< len(r.pages) {
		unmap_page(t.table, m.addr + uintptr(i) * PAGE_SIZE) // the page itself stays: others may map it
	}
	print("shm: {} closed {} pages at {x}; {} other users left\n", t.name, len(r.pages), m.addr, r.refs - 1)
	shm_release(r)
	m^ = {}
}

// Drop one use of a region (a mapping or a pending offer); free it at 0.
shm_release :: proc(r: ^Shm_Region) {
	r.refs -= 1
	if r.refs > 0 { return }
	for p in r.pages { page_free(p) }
	print("shm: region of {} pages freed\n", len(r.pages))
	delete(r.pages)
	free(r)
}

free_shm_slot :: proc(t: ^Task) -> (^Shm_Map, bool) {
	for &m in t.shm {
		if m.region == nil { return &m, true }
	}
	return nil, false
}

// shm_offer(addr, pid): offer the caller's region at addr to task `pid`. If that
// task is already waiting in shm_accept for it, it gets the region right away;
// otherwise the offer waits in its list for its next shm_accept.
sys_shm_offer :: proc "contextless" (addr, pid: u64) -> u64 {
	context = kernel_context()
	t := tasks[current]
	r: ^Shm_Region
	for m in t.shm {
		if m.region != nil && m.addr == uintptr(addr) { r = m.region }
	}
	if r == nil { return SYS_ERROR } // no region of ours starts there
	to: ^Task
	for c in tasks {
		if c.pid == pid && c.state != .Dead && c.table != &arch.level1 && c != t { to = c }
	}
	if to == nil { return SYS_ERROR } // no such program
	if to.state == .Accepting && (to.accepting_from == 0 || to.accepting_from == t.pid) {
		a, ok := shm_map_into(to, r)
		(^arch.Trap_Frame)(to.sp).x[0] = u64(a) if ok else SYS_ERROR // shm_accept's result
		to.state = .Ready
		return 0 if ok else SYS_ERROR
	}
	for &o in to.offers {
		if o.region == nil {
			o = {t.pid, r}
			r.refs += 1
			return 0
		}
	}
	return SYS_ERROR // its offer list is full
}

// shm_accept(from): map a region offered by `from` (0 = anyone) at the caller's
// next free spot and return its address. With no such offer yet, wait for one.
sys_shm_accept :: proc "contextless" (sp: uintptr, from: u64) -> uintptr {
	context = kernel_context()
	f := (^arch.Trap_Frame)(sp)
	t := tasks[current]
	for &o in t.offers {
		if o.region == nil || (from != 0 && o.from != from) { continue }
		r := o.region
		o = {}
		a, ok := shm_map_into(t, r)
		shm_release(r) // the offer's use: the mapping holds its own now
		f.x[0] = u64(a) if ok else SYS_ERROR
		return sp
	}
	if from != 0 { // don't wait forever for a task that doesn't exist
		alive := false
		for c in tasks {
			if c.pid == from && c.state != .Dead { alive = true }
		}
		if !alive {
			f.x[0] = SYS_ERROR
			return sp
		}
	}
	t.state = .Accepting
	t.accepting_from = from
	next := switch_to(sp, pick_next())
	arm_timer()
	return next
}

// Map region r into task t at its next free spot: one more use of r.
shm_map_into :: proc(t: ^Task, r: ^Shm_Region) -> (uintptr, bool) {
	slot, ok := free_shm_slot(t)
	if !ok { return 0, false }
	if t.ipc_next == 0 { t.ipc_next = USER_IPC_BASE }
	size := uintptr(len(r.pages)) * PAGE_SIZE
	if size > USER_IPC_END - t.ipc_next { return 0, false }
	start := t.ipc_next
	for p, i in r.pages {
		if !map_existing_page(t.table, start + uintptr(i) * PAGE_SIZE, p, USER_DATA) {
			for j in 0 ..< i { unmap_page(t.table, start + uintptr(j) * PAGE_SIZE) }
			return 0, false
		}
	}
	arch.sync_table()
	r.refs += 1
	t.ipc_next = start + size
	slot^ = {r, start}
	return start, true
}

// When a task ends (after shm_close_all): give back the offers it never
// accepted, and wake anyone waiting for an offer from it, with an error.
shm_task_ended :: proc(t: ^Task) {
	for &o in t.offers {
		if o.region != nil {
			shm_release(o.region)
			o = {}
		}
	}
	for c in tasks {
		if c.state == .Accepting && c.accepting_from == t.pid {
			(^arch.Trap_Frame)(c.sp).x[0] = SYS_ERROR
			c.state = .Ready
		}
	}
}
