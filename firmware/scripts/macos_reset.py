Import("env")
import sys
import time
import glob


SLIP_SYNC = b"\xc0\x00\x08\x24\x00\x00\x00\x00\x00\x07\x07\x12\x20" + (b"\x55" * 32) + b"\xc0"


def _find_usbmodem_port():
    ports = sorted(glob.glob("/dev/cu.usbmodem*"))
    return ports[0] if ports else None


def _is_in_download_mode(port):
    try:
        import serial
        s = serial.Serial(port, 115200, timeout=0.15)
        s.reset_input_buffer()
        s.write(SLIP_SYNC)
        time.sleep(0.15)
        resp = s.read(64)
        s.close()
        return b"\xc0\x01\x08" in resp
    except Exception:
        return False


def _enter_download_mode(port, explicit=False):
    try:
        import serial
    except ImportError:
        return port

    if _is_in_download_mode(port):
        print(f"[macos_reset] {port} is already in ROM download mode.")
        return port

    # 1) If running TinyUSB CDC (MAC-based serial port), 1200-baud touch triggers bootloader
    if len(port.split("usbmodem")[-1]) > 8:
        try:
            s = serial.Serial(port, 1200, timeout=0.1)
            s.dtr = False
            s.rts = False
            time.sleep(0.1)
            s.close()
        except Exception:
            pass
        time.sleep(1.2)
        new_port = port if (explicit and glob.glob(port)) else (_find_usbmodem_port() or port)
        if _is_in_download_mode(new_port):
            return new_port
        port = new_port

    # 2) USB-JTAG DTR/RTS reset sequence (proven working on macOS + ESP32-S3)
    try:
        s = serial.Serial(port, 115200, timeout=0.1)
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
    if explicit and glob.glob(port):
        return port
    return _find_usbmodem_port() or port


def before_upload(source, target, env):
    if sys.platform != "darwin":
        return

    explicit_port = env.subst("$UPLOAD_PORT")
    port = explicit_port or _find_usbmodem_port()
    if not port:
        return

    print(f"[macos_reset] Checking download mode on {port}...")
    final_port = _enter_download_mode(port, explicit=bool(explicit_port))
    print(f"[macos_reset] Using upload port: {final_port}")
    env.Replace(UPLOAD_PORT=final_port)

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
