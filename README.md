# vibeOS

A Linux distribution with a userspace written from scratch in Rust.

The current milestone boots Linux 7.1.5 in QEMU, starts a statically linked,
libc-free Rust PID 1, opens the `vibe-sh` serial console, and runs external
commands from `vibe-coreutils`. It also serves HTTP through `vibe-httpd`.
The shell includes `cd`, `pwd`, `ls`, `cat`, `mkdir`, `rm`, output
redirection, `uname`, `whoami`, and the colored `vibefetch` summary.
The HTTP index is loaded from a persistent ext4 volume at
`/var/www/index.html`.
HTTP/1.1 `GET` and `HEAD` connections are reused with bounded request and
timeout limits.

```sh
make smoke
make run
make data-reset
```

With `make run` active, the server is available at
`http://127.0.0.1:18080/`.
The web volume is reused across runs; `make data-reset` explicitly reseeds it.

The vibeOS code in this repository is MIT licensed. Linux is downloaded from
kernel.org and remains licensed under `GPL-2.0 WITH Linux-syscall-note`.
