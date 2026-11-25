"""Type into a terminal's line from a local keyboard.

Grabs the keyboards, so their keys reach only the terminal, and pushes what
they type into the tty's input queue with TIOCSTI, as if the terminal had sent
it. Pressing and releasing the toggle key hands the keyboards back to the
desktop, and again takes them.
"""

import argparse
import errno
import fcntl
import os
import select
import sys
import termios

import evdev
from evdev import ecodes
from xkbcommon import xkb

# evdev keycodes are offset by 8 in XKB.
XKB_OFFSET = 8

# What the Ampex 210 sends for its arrow keys.
ARROWS = {
    ecodes.KEY_UP: b"\x0b",
    ecodes.KEY_DOWN: b"\x16",
    ecodes.KEY_RIGHT: b"\x0c",
    ecodes.KEY_LEFT: b"\x08",
}


def translate(state, code):
    if code in ARROWS:
        return ARROWS[code]
    text = state.key_get_string(code + XKB_OFFSET)
    if not text or not text.isascii():
        return b""
    data = text.encode()
    if state.mod_name_is_active("Mod1", xkb.XKB_STATE_MODS_EFFECTIVE):
        data = b"\x1b" + data
    return data


def push(tty, data):
    # Opened per key: logging in hangs up the line, which kills open fds.
    fd = os.open(tty, os.O_WRONLY | os.O_NOCTTY)
    try:
        for byte in data:
            fcntl.ioctl(fd, termios.TIOCSTI, bytes([byte]))
    finally:
        os.close(fd)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--toggle", default="KEY_SCROLLLOCK",
                        help="evdev name of the key that hands the keyboards back and forth")
    parser.add_argument("tty")
    parser.add_argument("keyboards", nargs="+")
    args = parser.parse_args()

    toggle = ecodes.ecodes[args.toggle]
    state = xkb.Context().keymap_new_from_names().state_new()
    keyboards = [evdev.InputDevice(path) for path in args.keyboards]
    for keyboard in keyboards:
        keyboard.grab()
    grabbed = True
    pressed = set()
    toggling = False

    while True:
        ready, _, _ = select.select(keyboards, [], [])
        for keyboard in ready:
            try:
                events = list(keyboard.read())
            except OSError as e:
                if e.errno == errno.ENODEV:
                    sys.exit(0)
                raise
            for event in events:
                if event.type != ecodes.EV_KEY:
                    continue
                code, value = event.code, event.value
                if value == 1:
                    pressed.add(code)
                elif value == 0:
                    pressed.discard(code)
                if value != 2:
                    state.update_key(code + XKB_OFFSET,
                                     xkb.XKB_KEY_DOWN if value else xkb.XKB_KEY_UP)

                if code == toggle:
                    toggling = True
                elif grabbed and value and not toggling:
                    push(args.tty, translate(state, code))

                # Switched only once every key is up, so the desktop never
                # sees a press without its release or the other way around.
                if toggling and not pressed:
                    toggling = False
                    grabbed = not grabbed
                    for k in keyboards:
                        if grabbed:
                            k.grab()
                        else:
                            k.ungrab()
                    print("typing on the terminal" if grabbed else "typing on the desktop",
                          flush=True)


if __name__ == "__main__":
    main()
