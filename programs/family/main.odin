package family

import "lib:numfmt"
import "programs:std"

// spawn and wait: start two children, collect their exit codes.
@(export, link_name = "program_main")
main :: proc "c" () {
	buf: [128]u8
	say :: proc "contextless" (buf: []u8, template: string, args: ..any) {
		std.write(numfmt.format(buf, template, ..args))
	}
	slow := std.spawn("child", 3) // ends after 300 ms
	fast := std.spawn("child", 1) // ends after 100 ms: before we wait for it
	say(buf[:], "family: spawned child 3 (pid {}) and child 1 (pid {})\n", slow, fast)

	say(buf[:], "family: waiting for pid {}...\n", slow)
	code := std.wait(slow) // blocks: child 1 ends meanwhile, and waits for us
	say(buf[:], "family: pid {} exited with {}\n", slow, code)
	code = std.wait(fast)  // already ended: right away
	say(buf[:], "family: pid {} exited with {}\n", fast, code)

	say(buf[:], "family: wait(pid {}) again -> {}\n", fast, "refused" if std.wait(fast) == std.ERROR else "?!")
	say(buf[:], "family: spawn(\"nosuch\") -> {}\n", "refused" if i64(std.spawn("nosuch")) < 0 else "?!")
	std.exit(7)
}
