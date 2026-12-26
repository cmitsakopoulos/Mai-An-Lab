"""Optional terminal example for Unix. Escape cancels without waiting for Return."""

import os
import sys
import termios


class Cancelled(Exception):
    pass


def ask(label, *, hidden=False):
    if not sys.stdin.isatty():
        raise ValueError("A terminal is required.")
    fd = sys.stdin.fileno()
    original = termios.tcgetattr(fd)
    mode = termios.tcgetattr(fd)
    mode[3] &= ~(termios.ICANON | termios.ECHO | termios.ECHONL)
    mode[6][termios.VMIN] = 1
    mode[6][termios.VTIME] = 0
    value = bytearray()
    try:
        termios.tcsetattr(fd, termios.TCSAFLUSH, mode)
        print(label, end="", flush=True)
        while True:
            key = os.read(fd, 1)
            if key in (b"", b"\x1b", b"\x04"):
                raise Cancelled
            if key in (b"\n", b"\r"):
                try:
                    return value.decode()
                except UnicodeDecodeError:
                    raise ValueError("Invalid terminal input.") from None
            if key in (b"\x08", b"\x7f"):
                if value:
                    while value.pop() & 0xc0 == 0x80 and value:
                        pass
                    if not hidden:
                        print("\b \b", end="", flush=True)
            elif key >= b" ":
                value.extend(key)
                if not hidden:
                    os.write(sys.stdout.fileno(), key)
    finally:
        termios.tcsetattr(fd, termios.TCSAFLUSH, original)
        print(flush=True)
