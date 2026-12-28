package family

import "programs:std"

// spawn and wait: start programs as children, and collect how they ended.
@(export, link_name = "program_main")
main :: proc "c" () {
	// 1. A child that exits normally: wait blocks until it's done.
	id := std.spawn("child")
	std.printf("family: started child as task {}, waiting for it...\n", id)
	code, ok := std.wait(id)
	std.printf("family: child ended with exit code {}\n", code)

	// 2. A child that crashes: the kernel ends it, and wait reports 255.
	id = std.spawn("crashme")
	code, ok = std.wait(id)
	std.printf("family: crashme ended with exit code {}\n", code)

	// 3. Two at once; collecting the second first is fine too.
	a := std.spawn("selfmod")
	b := std.spawn("oob")
	code_b, _ := std.wait(b)
	code_a, _ := std.wait(a)
	std.printf("family: oob -> {}, selfmod -> {}\n", code_b, code_a)

	// 4. What the kernel must refuse.
	std.printf("family: spawn(\"nosuch\") -> {}\n", std.spawn("nosuch"))
	_, ok = std.wait(id)
	std.printf("family: waiting for crashme again -> {}\n", "ok" if ok else "refused")
	_, ok = std.wait(0)
	std.printf("family: waiting for the shell (not my child) -> {}\n", "ok" if ok else "refused")
	std.exit(3)
}
