package seed

import "lib:fs"
import "lib:numfmt"
import "programs:std"

// seed: format the disk, then fill it with folders and files that look like
// a machine someone has been using: /etc settings, /var/log, a home folder
// with documents, projects, pictures and downloads. What goes in is picked
// at random (seeded from the clock), so every run gives a different disk.
//
// It only uses what any program can: the format syscall, then mkdir, open,
// write. The kernel puts /bin back itself when it formats.

text: [256]u8 // for numfmt.format
path: [256]u8

say :: proc "contextless" (template: string, args: ..any) {
	std.write(numfmt.format(text[:], template, ..args))
}

folders, files, bytes: int

@(export, link_name = "program_main")
main :: proc "c" () {
	std.write("seed ERASES the disk and fills it with sample files and folders.\n")
	if !confirm("Go ahead? [y]es / [n]o: ") {
		std.write("Nothing was changed.\n")
		return
	}
	if std.format() < 0 {
		std.write("seed: the kernel couldn't format the disk\n")
		std.exit(1)
	}
	rng = std.clock() ~ (std.uptime() << 20) | 1

	system()
	home()
	say("Done: {} folders, {} files, {} KB. The shell's folder was on the old disk: cd / first.\n",
		folders, files, (bytes + 1023) / 1024)
}

// ---- The system part: the same skeleton every time, some random contents ----

system :: proc "contextless" () {
	for d in ([?]string{"/etc", "/var", "/var/log", "/usr", "/usr/share", "/usr/share/doc",
	                   "/usr/share/dict", "/tmp", "/home"}) { dir(d) }

	file("/etc/hostname", "bifrost\n")
	file("/etc/os-release", `NAME="Bifrost"
PRETTY_NAME="Bifrost 0.1"
VERSION="0.1"
ID=bifrost
ARCH=aarch64
`)
	file("/etc/motd", "Welcome to Bifrost.\nType help for the list of commands.\n")
	file("/etc/fstab", "# device    mount  type  options\nvirtio-blk  /      bffs  rw\n")
	file("/etc/hosts", "127.0.0.1   localhost\n::1         localhost\n127.0.1.1   bifrost\n")
	file("/etc/timezone", "Europe/Sarajevo\n")
	begin()
	put("root:x:0:0:root:/root:/bin/shell\n")
	put("user:x:1000:1000:User:/home/user:/bin/shell\n")
	file("/etc/passwd", end())

	// The boot log: the kernel's messages, with uptimes in front.
	begin()
	t := 0
	for m in BOOT_MESSAGES {
		t += 50 + int(rand(4000))
		put("["); put_pad(t / 1_000_000, 5, ' '); put("."); put_pad(t % 1_000_000, 6, '0'); put("] ")
		put(m); put("\n")
	}
	file("/var/log/boot.log", end())

	// The shell's history: commands someone might have typed.
	begin()
	for _ in 0 ..< 20 + rand(20) { put(pick(COMMANDS[:])); put("\n") }
	file("/var/log/shell.log", end())

	dir("/usr/share/doc/bifrost")
	file("/usr/share/doc/bifrost/README", `Bifrost
=======

A small operating system written in Odin for 64-bit ARM, run in QEMU.

It has a compositor with windows, a terminal and a shell, and a file
system (BFFS) with 4 KB blocks, inodes and folders. Programs live in
/bin and talk to the kernel through system calls.

Start with:  help
`)
	begin()
	for w in WORDS { put(w); put("\n") }
	file("/usr/share/dict/words", end())
}

// ---- The home folder ----

home :: proc "contextless" () {
	dir("/home/user")
	for d in ([?]string{"Documents", "Documents/journal", "Downloads", "Pictures", "Music", "Projects"}) {
		dir(join("/home/user/", d))
	}
	file("/home/user/.profile", "# run when the shell starts\ncd /home/user\n")

	// Documents: notes on random topics, a todo list, meetings, a budget, recipes.
	for i in choose(3 + int(rand(3)), len(TOPICS)) { notes(TOPICS[i]) }
	todo()
	for _ in 0 ..< 2 + rand(3) { meeting() }
	budget()
	for _ in 0 ..< 1 + rand(2) { recipe() }
	for _ in 0 ..< 4 + rand(5) { journal() }

	// Projects: a few folders, each with a README and some source.
	for i in choose(2 + int(rand(3)), len(PROJECTS)) { project(PROJECTS[i]) }

	// Pictures: real images (PPM: a text header, then raw pixels).
	for _ in 0 ..< 3 + rand(4) { picture() }

	// Music: a playlist (text) and some songs (binary, with an ID3 header).
	begin()
	put("#EXTM3U\n")
	for _ in 0 ..< 6 + rand(6) {
		a, s := pick(ARTISTS[:]), pick(SONGS[:])
		put("#EXTINF:"); put_int(150 + int(rand(150))); put(","); put(a); put(" - "); put(s); put("\n")
		put(a); put(" - "); put(s); put(".mp3\n")
	}
	file("/home/user/Music/favorites.m3u", end())
	for _ in 0 ..< 2 + rand(3) {
		name := numfmt.format(text[:], "/home/user/Music/{} - {}.mp3", pick(ARTISTS[:]), pick(SONGS[:]))
		blob(name, "ID3\x04\x00\x00", 4096 + int(rand(12000)))
	}

	// Downloads: a mix.
	blob("/home/user/Downloads/paper.pdf", "%PDF-1.4\n%\xe2\xe3\xcf\xd3\n", 20000 + int(rand(20000)))
	blob("/home/user/Downloads/odin-dev-2026-12.zip", "PK\x03\x04", 30000 + int(rand(30000)))
	begin()
	for i in 0 ..< 5 + rand(5) {
		if i > 0 { put("\n") }
		sentence()
	}
	put("\n")
	file("/home/user/Downloads/readme-first.txt", end())
}

notes :: proc "contextless" (topic: string) {
	begin()
	put("# Notes: "); put(topic); put("\n\n")
	paragraph(); put("\n")
	for _ in 0 ..< 3 + rand(4) { put("- "); phrase(4 + int(rand(6))); put("\n") }
	put("\n"); paragraph()
	file(numfmt.format(text[:], "/home/user/Documents/notes-{}.md", slug(topic)), end())
}

todo :: proc "contextless" () {
	begin()
	put("# TODO\n\n")
	for _ in 0 ..< 5 + rand(6) {
		put("[x] " if rand(3) == 0 else "[ ] "); put(pick(TASKS[:])); put("\n")
	}
	file("/home/user/Documents/todo.md", end())
}

meeting :: proc "contextless" () {
	m, d := 1 + int(rand(12)), 1 + int(rand(28))
	begin()
	put("Meeting 2026-"); put_pad(m, 2, '0'); put("-"); put_pad(d, 2, '0'); put("\n")
	put("Attendees: ")
	for i in 0 ..< 2 + rand(3) { if i > 0 { put(", ") }; put(pick(NAMES[:])) }
	put("\n\nAgenda\n")
	for _ in 0 ..< 2 + rand(3) { put("  * "); phrase(3 + int(rand(5))); put("\n") }
	put("\nDecisions\n")
	for _ in 0 ..< 1 + rand(3) { put("  * "); phrase(5 + int(rand(6))); put("\n") }
	put("\nNext: "); put(pick(TASKS[:])); put(" ("); put(pick(NAMES[:])); put(")\n")
	file(numfmt.format(text[:], "/home/user/Documents/meeting-2026-{}-{}.txt", pad2(m), pad2(d)), end())
}

budget :: proc "contextless" () {
	begin()
	put("month,rent,food,transport,fun,saved\n")
	for m in MONTHS {
		put(m)
		for base in ([?]int{450, 280, 60, 90, 150}) { put(","); put_int(base + int(rand(u64(base / 3)))) }
		put("\n")
	}
	file("/home/user/Documents/budget-2026.csv", end())
}

recipe :: proc "contextless" () {
	dish := pick(DISHES[:])
	begin()
	put(dish); put("\n\nIngredients\n")
	for _ in 0 ..< 4 + rand(4) {
		put("  "); put_int(1 + int(rand(4))); put(" "); put(pick(INGREDIENTS[:])); put("\n")
	}
	put("\nSteps\n")
	steps := [?]string{"Mix the dry ingredients.", "Heat the pan.", "Stir until smooth.",
		"Cook for ten minutes.", "Let it rest.", "Serve warm."}
	for s, i in steps[:3 + rand(4)] { put("  "); put_int(i + 1); put(". "); put(s); put("\n") }
	file(numfmt.format(text[:], "/home/user/Documents/recipe-{}.txt", slug(dish)), end())
}

journal :: proc "contextless" () {
	m, d := 1 + int(rand(12)), 1 + int(rand(28))
	begin()
	paragraph(); put("\n"); paragraph()
	file(numfmt.format(text[:], "/home/user/Documents/journal/2026-{}-{}.txt", pad2(m), pad2(d)), end())
}

project :: proc "contextless" (name: string) {
	base := join("/home/user/Projects/", name)
	dir(base)
	dir(numfmt.format(text[:], "{}/src", base))

	begin()
	put("# "); put(name); put("\n\n")
	paragraph()
	put("\n## Build\n\n    odin build src -out:build/"); put(name); put("\n\n## Status\n\n")
	for _ in 0 ..< 2 + rand(3) { put("- [ ] "); put(pick(TASKS[:])); put("\n") }
	file(numfmt.format(text[:], "{}/README.md", base), end())
	file(numfmt.format(text[:], "{}/.gitignore", base), "build/\n*.o\n")

	begin()
	put("package "); put(underscores(name)); put(`

import "core:fmt"

main :: proc() {
	fmt.println("`); put(name); put(`")
	for i in 0 ..< `); put_int(3 + int(rand(10))); put(` {
		step(i)
	}
}

step :: proc(i: int) {
	// TODO: `); phrase(4 + int(rand(4))); put(`
	fmt.printf("step %d\n", i)
}
`)
	file(numfmt.format(text[:], "{}/src/main.odin", base), end())
}

// A small picture: a soft gradient between two random colors, with noise.
picture :: proc "contextless" () {
	W, H :: 96, 64
	begin()
	put("P6\n"); put_int(W); put(" "); put_int(H); put("\n255\n")
	r0, g0, b0 := int(rand(256)), int(rand(256)), int(rand(256))
	r1, g1, b1 := int(rand(256)), int(rand(256)), int(rand(256))
	for y in 0 ..< H {
		for x in 0 ..< W {
			t := (x + y) * 255 / (W + H - 2)
			n := int(rand(24)) - 12
			put_byte(u8(clamp(r0 + (r1 - r0) * t / 255 + n, 0, 255)))
			put_byte(u8(clamp(g0 + (g1 - g0) * t / 255 + n, 0, 255)))
			put_byte(u8(clamp(b0 + (b1 - b0) * t / 255 + n, 0, 255)))
		}
	}
	put_byte(0) // past the pixels: marks it as binary for the explorer
	name := numfmt.format(text[:], "/home/user/Pictures/{}-{}.ppm", pick(PLACES[:]), pad3(1 + int(rand(999))))
	file(name, end())
}

// A file that starts with `magic` and then has n bytes of noise.
blob :: proc "contextless" (name, magic: string, n: int) {
	begin()
	put(magic)
	for _ in 0 ..< n { put_byte(u8(rand(256))) }
	file(name, end())
}

// ---- Words into text ----

phrase :: proc "contextless" (n: int) {
	for i in 0 ..< n {
		if i > 0 { put(" ") }
		put(pick(WORDS[:]))
	}
}

sentence :: proc "contextless" () {
	start := len_
	phrase(6 + int(rand(10)))
	if start < len(buf) && buf[start] >= 'a' && buf[start] <= 'z' { buf[start] -= 32 }
	put(".")
}

// A few sentences, wrapped at 72 columns like a text editor would.
paragraph :: proc "contextless" () {
	start := len_
	for i in 0 ..< 3 + rand(4) {
		if i > 0 { put(" ") }
		sentence()
	}
	col := 0
	last_space := -1
	for i in start ..< len_ {
		if buf[i] == ' ' { last_space = i }
		col += 1
		if col > 72 && last_space >= 0 {
			buf[last_space] = '\n'
			col = i - last_space
			last_space = -1
		}
	}
	put("\n")
}

// ---- The content buffer ----

buf:  [64 * 1024]u8
len_: int

begin :: proc "contextless" () { len_ = 0 }
end   :: proc "contextless" () -> string { return string(buf[:len_]) }
put :: proc "contextless" (s: string) {
	n := copy(buf[len_:], s)
	len_ += n
}
put_byte :: proc "contextless" (b: u8) { if len_ < len(buf) { buf[len_] = b; len_ += 1 } }
put_int :: proc "contextless" (n: int) { put(numfmt.format(text[:], "{}", n)) }
put_pad :: proc "contextless" (n, width: int, fill: u8) {
	digits := numfmt.format(text[:], "{}", n)
	for _ in len(digits) ..< width { put_byte(fill) }
	put(digits)
}

// Each call gets the next of 4 buffers, so a few can be used in one format()
// ("2026-{}-{}" with pad2(m) and pad2(d)) without overwriting each other.
pad_buf:  [4][8]u8
pad_next: int
pad2 :: proc "contextless" (n: int) -> string { return padded(n, 2) }
pad3 :: proc "contextless" (n: int) -> string { return padded(n, 3) }
padded :: proc "contextless" (n, width: int) -> string {
	out := pad_buf[pad_next][:]
	pad_next = (pad_next + 1) % len(pad_buf)
	n := n
	for i := width - 1; i >= 0; i -= 1 { out[i] = u8('0' + n % 10); n /= 10 }
	return string(out[:width])
}

// "Home Lab" -> "home-lab"; "tiny-lisp" -> "tiny_lisp"
slug_buf: [64]u8
slug :: proc "contextless" (s: string) -> string {
	n := 0
	for c in transmute([]u8)s {
		if n == len(slug_buf) { break }
		slug_buf[n] = c + 32 if c >= 'A' && c <= 'Z' else ('-' if c == ' ' else c)
		n += 1
	}
	return string(slug_buf[:n])
}
underscores :: proc "contextless" (s: string) -> string {
	n := copy(slug_buf[:], s)
	for &c in slug_buf[:n] { if c == '-' { c = '_' } }
	return string(slug_buf[:n])
}

join_buf: [256]u8
join :: proc "contextless" (a, b: string) -> string {
	n := copy(join_buf[:], a)
	n += copy(join_buf[n:], b)
	return string(join_buf[:n])
}

// ---- The file system ----

dir :: proc "contextless" (p: string) {
	n := copy(path[:], p) // p may live in `text`, which say() reuses
	name := string(path[:n])
	if err := std.mkdir(name); err != nil { say("  {}: {}\n", name, fs.error_text(err)); return }
	folders += 1
	say("  {}/\n", name)
}

file :: proc "contextless" (p: string, data: string) {
	n := copy(path[:], p) // p may live in `text`, which say() reuses
	name := string(path[:n])
	fd, err := std.open(name, fs.OPEN_WRITE | fs.OPEN_CREATE | fs.OPEN_TRUNCATE)
	if err == nil {
		_, err = std.fwrite(fd, transmute([]u8)data)
		std.close(fd)
	}
	if err != nil { say("  {}: {}\n", name, fs.error_text(err)); return }
	files += 1
	bytes += len(data)
	say("  {}  ({} bytes)\n", name, len(data))
}

// ---- Randomness: xorshift64 ----

rng: u64
rand :: proc "contextless" (n: u64) -> u64 {
	rng ~= rng << 13; rng ~= rng >> 7; rng ~= rng << 17
	return rng % n
}
pick :: proc "contextless" (list: []string) -> string { return list[rand(u64(len(list)))] }

// n different numbers below `of`, in random order (a partial shuffle).
choose_buf: [32]int
choose :: proc "contextless" (n, of: int) -> []int {
	of := min(of, len(choose_buf))
	for i in 0 ..< of { choose_buf[i] = i }
	n := min(n, of)
	for i in 0 ..< n {
		j := i + int(rand(u64(of - i)))
		choose_buf[i], choose_buf[j] = choose_buf[j], choose_buf[i]
	}
	return choose_buf[:n]
}

confirm :: proc "contextless" (question: string) -> bool {
	std.write(question)
	for {
		ev, ok := std.read_key()
		if !ok { std.write("(no terminal to ask in)\n"); return false }
		switch ev.char {
		case 'y', 'Y': std.write("y\n"); return true
		case 'n', 'N': std.write("n\n"); return false
		}
	}
}

// ---- The pools things are picked from ----

WORDS := [?]string{
	"the", "a", "system", "kernel", "window", "folder", "idea", "plan", "river", "bridge",
	"quiet", "fast", "small", "simple", "morning", "evening", "coffee", "train", "city", "garden",
	"memory", "page", "block", "task", "timer", "screen", "letter", "friend", "weekend", "project",
	"works", "needs", "makes", "keeps", "finds", "moves", "breaks", "starts", "waits", "reads",
	"after", "before", "under", "over", "with", "without", "again", "slowly", "today", "later",
	"bright", "heavy", "old", "new", "strange", "careful", "tired", "happy", "green", "cold",
}
TOPICS := [?]string{"Paging", "Schedulers", "File Systems", "Odin", "Compilers", "Home Lab",
	"Reading List", "Networking", "Travel", "Interrupts"}
TASKS := [?]string{"fix the resize race", "write tests for the heap", "call the bank",
	"buy groceries", "clean up the README", "back up the disk", "read the ARM manual chapter on MMU",
	"renew passport", "reply to the email", "profile the compositor", "water the plants",
	"try demand paging for stacks", "book the dentist"}
NAMES := [?]string{"Amra", "Haris", "Lejla", "Mirza", "Sara", "Tarik", "Ena", "Adnan", "Nina", "Kenan"}
MONTHS := [?]string{"Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"}
DISHES := [?]string{"Pancakes", "Lentil Soup", "Burek", "Banana Bread", "Tomato Pasta", "Chili"}
INGREDIENTS := [?]string{"cup flour", "eggs", "cup milk", "tbsp butter", "onion", "cloves garlic",
	"tsp salt", "cup lentils", "tomatoes", "tbsp olive oil", "bananas", "tsp paprika"}
PROJECTS := [?]string{"raytracer", "chess-engine", "weather-cli", "tiny-lisp", "pixel-editor",
	"http-server", "sudoku", "markdown-parser"}
PLACES := [?]string{"mostar", "sarajevo", "beach", "mountains", "lake", "sunset", "forest", "trip"}
ARTISTS := [?]string{"Northern Lights", "The Quiet Rooms", "Paper Moons", "Low Tide", "Aurora Drive"}
SONGS := [?]string{"Slow River", "Afterglow", "Night Train", "Glass Houses", "Static", "Homeward"}
COMMANDS := [?]string{"ls", "cd /home/user", "ls Documents", "cat todo.md", "pwd", "help",
	"cd Projects", "ls /bin", "cat /etc/motd", "mkdir tmp", "write note.txt remember the milk",
	"rm note.txt", "cd ..", "clear", "files /home/user"}
BOOT_MESSAGES := [?]string{
	"Bifrost 0.1 (aarch64) booting",
	"mmu: kernel tables ready, RAM mapped at 0x40000000",
	"pages: 21504 pages in the pool (84 MB)",
	"heap: kernel heap ready",
	"gic: GICv3 distributor and redistributor on",
	"timer: tickless, 50 ms slices",
	"ramfb: 2880x1760 framebuffer",
	"virtio: keyboard found",
	"virtio: block device found (32 MB)",
	"fs: mounted BFFS, 8192 blocks",
	"fs: /bin: programs installed",
	"tasks: taskbar started",
	"tasks: terminal started",
	"interrupts on",
}
