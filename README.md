# vibeOS

A Linux distribution with a userspace written from scratch in Rust.

The current milestone boots Linux 7.1.5 in QEMU, starts a statically linked,
libc-free Rust PID 1, opens the `vibe-sh` serial console, and runs external
commands from `vibe-coreutils`. It also serves HTTP through `vibe-httpd`.
The shell includes `cd`, `pwd`, `ls`, `cat`, `uname`, `whoami`, and the
colored `vibefetch` summary.
The HTTP index is loaded from `/var/www/index.html` inside the image.
HTTP/1.1 `GET` and `HEAD` connections are reused with bounded request and
timeout limits.

```sh
make smoke
make run
```

With `make run` active, the server is available at
`http://127.0.0.1:18080/`.

The vibeOS code in this repository is MIT licensed. Linux is downloaded from
kernel.org and remains licensed under `GPL-2.0 WITH Linux-syscall-note`.
