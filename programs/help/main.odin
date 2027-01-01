package help

import "programs:std"

// Lists what can be typed in the shell. Every command is a program in /bin,
// except cd, which the shell does itself (it changes the SHELL's folder).

@(export, link_name = "program_main")
main :: proc "c" () {
	std.write(`Commands (programs in /bin):
  ls [PATH]           list a folder (default: the current one)
  cat FILE...         print files
  write FILE TEXT     make FILE hold TEXT (and a newline)
  mkdir PATH...       make folders
  rm PATH...          remove files and empty folders
  pwd                 print the current folder
  clear               empty the screen
  format              put an empty file system on the disk
  seed                format, then fill the disk with sample files and folders
  files [PATH]        browse folders and read files in a window (default: /)
  shutdown            turn the machine off
Built into the shell:
  cd [PATH]           change folder (default: /)
  quit                close the shell and its terminal
Paths: /a/b from the root, a/b from the current folder, .. is the parent.
Keys: Tab completes names, Up/Down recall lines, Left/Right/Home/End edit,
  Ctrl+C stops the running program, Shift+Up/Down scroll back.
Windows: Cmd+Space opens programs, Cmd+Q closes one, Cmd+1..9 focus,
  Cmd+Arrow moves, Cmd+Alt+Arrow resizes (Shift: small steps), Esc unfocuses.
A name with a / in it runs that file: ./tool, /bin/ls.
`)
}
