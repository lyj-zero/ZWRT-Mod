#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Exercise the monitor using a mock G7615AV5. Set TEST_SH='busybox ash' to test ash."""

import fcntl
import os
from pathlib import Path
import shlex
import signal
import subprocess
import tempfile
import time
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "g7615av5-wifi-watch.sh"


class WatchTest(unittest.TestCase):
    def file(self, name, data, tool=False):
        p = self.root / name
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(data)
        if tool:
            p.chmod(0o755)
        return p

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.env = dict(os.environ, PATH=f"{tmp.name}:/usr/bin:/bin", FIXTURE=tmp.name)
        self.shell = shlex.split(os.environ.get("TEST_SH", "/bin/sh"))
        self.script = self.root / "watch.sh"
        source = SCRIPT.read_text()
        for fs in ("sys", "proc"):
            line = f"{fs}=/{fs}\n"
            self.assertIn(line, source)
            source = source.replace(line, f'{fs}="$FIXTURE/{fs}"\n')
        # BusyBox may prefer built-in applets to the test tools in PATH.
        source = source.replace(' cat "$dir/', ' "$FIXTURE/cat" "$dir/')
        source = source.replace('|| sleep "', '|| "$FIXTURE/sleep" "')
        self.script.write_text(source)
        self.compat = self.file("proc/device-tree/compatible", "zte,g7615av5\0zte,zx279133\0")
        self.file("proc/uptime", "124.00 3.0\n")
        self.debug = self.root / "sys/kernel/debug/ieee80211"
        for n in (0, 3, 7):
            base = f"sys/class/ieee80211/phy{n}"
            self.file(f"{base}/device/vendor", "0x14c3\n")
            self.file(f"{base}/device/device", "0x7906\n" if n else "0x7990\n")
            self.file(f"{base}/index", f"{n}\n")
        self.file("sys/class/net/main5/carrier", "1\n")
        self.file("sys/class/net/main2/carrier", "0\n")
        self.idx = self.file(self.debug / "phy3/mt76/regidx", "4294967295\n")
        self.rf = self.file(self.idx.with_name("rf_regval"), "0x00000000\n")
        self.file("sleep", """#!/bin/sh
t=$(cut -d. -f1 "$FIXTURE/proc/uptime")
echo "$((t + $1)).00 0" > "$FIXTURE/proc/uptime"
""", tool=True)
        self.file("cat", r"""#!/bin/sh
index=$(dirname "$1")/regidx
read -r n < "$index"
echo "$n" >> "$FIXTURE/reads"
case "$MOCK_RF" in
    busy) echo 11011 > "$index" ;;
    error) echo 'private error' >&2; exit 1 ;;
    invalid) echo 0x1234ZZZZ; exit 0 ;;
    slow) /bin/sleep 0.3 ;;
esac
if [ "$n" = "$(( (2 << 24) | 0x5c4 ))" ]; then
    read -r t idle < "$FIXTURE/proc/uptime"
    if [ "$t" = 124.00 ]; then echo 0x0497095f; else echo 0x00970000; fi
else
    exec /bin/cat "$1"
fi
""", tool=True)
        self.file("iw", r"""#!/bin/sh
echo "$*" >> "$FIXTURE/iw-calls"
case "$*" in
dev)
    [ "$MOCK_IW" != fail ] || { echo "private error" >&2; exit 1; }
    [ "$MOCK_IW" != empty ] || exit 0
    echo 'phy#0
    Interface foreign
        type AP
        channel 149 (5745 MHz), width: 80 MHz
phy#3
    Interface main5
        addr aa:bb:cc:dd:ee:ff
        ssid private
        type AP
        channel 36 (5180 MHz), width: 160 MHz, center1: 5250 MHz
phy#7
    Interface main2
        type AP
        channel 1 (2412 MHz), width: 40 MHz, center1: 2422 MHz' ;;
'dev main5 survey dump')
    [ "$MOCK_IW" != missing ] || exit 1
    echo 'Survey data from main5
    frequency: 5180 MHz [in use]
    channel active time: 12345 ms
    channel receive time: 0 ms
    channel BSS receive time: 0 ms
    channel transmit time: 390 ms
    frequency: 5220 MHz
    channel receive time: 321 ms' ;;
'dev main2 survey dump')
    echo 'frequency: 2412 MHz [in use]
    channel receive time: 345 ms' ;;
*) exit 3 ;;
esac
""", tool=True)

    def run_watch(self, *args, status=0, **env):
        result = subprocess.run(
            [*self.shell, self.script, *(args or ("1",))], env={**self.env, **env},
            capture_output=True, text=True, timeout=10,
        )
        self.assertEqual(result.returncode, status, result.stderr)
        for secret in ("private", "main5", "aa:bb:cc:dd:ee:ff", "foreign"):
            self.assertNotIn(secret, result.stdout + result.stderr)
        self.assertEqual(self.rf.read_text(), "0x00000000\n")
        return result

    def test_samples(self):
        out = self.run_watch("11").stdout
        self.assertIn("up=124 5g ch=36 freq=5180 width=160 carrier=1 ms=12345/0/0/390", out)
        self.assertIn("up=134 2g ch=1 freq=2412 width=40 carrier=0 ms=NA/345/NA/NA", out)
        self.assertEqual(out.count("p2=0497095f/00000000"), 1)
        self.assertEqual(out.count("p2=00970000/00000000"), 1)
        self.assertEqual(self.idx.read_text(), "4294967295\n")
        expected = [str((p << 24) | o) for p in range(5)
                    for o in [0x5C4, 0x84, 0x80, 0x464, 0x8E8, 0x908]]
        self.assertEqual((self.root / "reads").read_text().splitlines(), expected * 2)
        self.assertEqual((self.root / "iw-calls").read_text().splitlines(),
                         ["dev", "dev main2 survey dump", "dev main5 survey dump"] * 2)

    def test_unavailable_is_not_zero(self):
        self.assertIn("iw=unavailable", self.run_watch(MOCK_IW="fail").stdout)
        self.assertIn("5g ap=no-channel", self.run_watch(MOCK_IW="empty").stdout)
        self.assertIn("carrier=1 ms=NA/NA/NA/NA", self.run_watch(MOCK_IW="missing").stdout)
        for mock in ("invalid", "error"):
            self.assertNotIn("p0=", self.run_watch(status=1, MOCK_RF=mock).stdout)
            self.assertEqual(self.idx.read_text(), "4294967295\n")

    def test_invalid_duration(self):
        for args in [("",), ("01",), ("0",), ("-1",), ("3601",), ("a",), ("1", "2")]:
            self.run_watch(*args, status=2)
        self.assertFalse((self.root / "reads").exists())

    def test_hardware_checks(self):
        self.compat.write_text("zte,g7615av5-test\0")
        self.assertIn("requires", self.run_watch(status=1).stderr)
        self.compat.write_text("zte,g7615av5\0")
        (self.root / "sys/class/ieee80211/phy3/device/device").write_text("0x7915\n")
        self.assertIn("MT7916", self.run_watch(status=1).stderr)
        self.assertFalse((self.root / "reads").exists())

    def test_busy_and_external_change(self):
        fd = os.open(self.debug, os.O_RDONLY)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX)
            self.assertIn("busy", self.run_watch(status=1).stderr)
            self.assertFalse((self.root / "reads").exists())
        finally:
            os.close(fd)
        self.assertIn("changed", self.run_watch(status=1, MOCK_RF="busy").stderr)
        self.assertEqual(self.idx.read_text(), "11011\n")

    def test_signal_restores_index(self):
        with subprocess.Popen([*self.shell, self.script, "1"],
                              env={**self.env, "MOCK_RF": "slow"},
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE) as proc:
            for _ in range(200):
                if (self.root / "reads").exists():
                    break
                time.sleep(0.01)
            proc.send_signal(signal.SIGTERM)
            _, err = proc.communicate(timeout=5)
            self.assertEqual(proc.returncode, 143, err)
        self.assertTrue((self.root / "reads").exists())
        self.assertEqual(self.idx.read_text(), "4294967295\n")


if __name__ == "__main__":
    unittest.main()
