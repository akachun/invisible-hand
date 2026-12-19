Import("env")
import sys
import time
import glob


def _find_usbmodem_port():
    ports = sorted(glob.glob("/dev/cu.usbmodem*"))
    return ports[0] if ports else None


def _enter_download_mode(port):
    try:
        import serial
    except ImportError:
        return port

    # 1) Try 1200-baud touch (reboots TinyUSB CDC firmware into ROM download mode)
    try:
        s = serial.Serial(port, 1200, timeout=0.1)
        s.dtr = False
        s.rts = False
        time.sleep(0.1)
        s.close()
    except Exception:
        pass

    time.sleep(1.0)
    new_port = _find_usbmodem_port() or port

    # 2) Also perform ESP32-S3 USB-JTAG DTR/RTS reset cleanly in case it was on JTAG mode
    try:
        s = serial.Serial(new_port, 115200, timeout=0.1)
        s.rts = False
        s.dtr = False
        time.sleep(0.05)
        s.dtr = True
        s.rts = False
        time.sleep(0.05)
        s.rts = True
        s.dtr = False
        time.sleep(0.05)
        s.rts = False
        s.dtr = False
        s.close()
    except Exception:
        pass

    time.sleep(1.0)
    return _find_usbmodem_port() or new_port


def before_upload(source, target, env):
    if sys.platform != "darwin":
        return

    port = env.subst("$UPLOAD_PORT") or _find_usbmodem_port()
    if not port:
        return

    print(f"[macos_reset] Entering ESP32-S3 download mode from {port}...")
    final_port = _enter_download_mode(port)
    print(f"[macos_reset] Using upload port: {final_port}")
    env.Replace(UPLOAD_PORT=final_port)

    # Switch esptool to --before no_reset since we already entered download mode cleanly
    flags = list(env.get("UPLOADERFLAGS", []))
    new_flags = []
    skip_next = False
    for i, f in enumerate(flags):
        if skip_next:
            skip_next = False
            continue
        if f == "--before" and i + 1 < len(flags):
            new_flags.extend(["--before", "no_reset"])
            skip_next = True
        else:
            new_flags.append(f)
    env.Replace(UPLOADERFLAGS=new_flags)


env.AddPreAction("upload", before_upload)
