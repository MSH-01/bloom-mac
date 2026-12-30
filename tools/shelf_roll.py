#!/usr/bin/env python3
"""Makes the throwaway roll for GR_LABTEST=shelf: copies of the JPEGs given, dated over three days.
   tools/shelf_roll.py photo.JPG ..."""
import os, re, shutil, sys
roll = "/tmp/gr-shelf-roll/100RICOH"
for d in ("/tmp/gr-shelf-roll", "/tmp/gr-shelf-state"): shutil.rmtree(d, ignore_errors=True)
os.makedirs(roll)
times = ["2026:12:20 10:00:%02d" % s for s in (0, 6, 14)] + ["2026:12:20 15:%02d:00" % m for m in (2, 30)] + ["2026:12:22 09:00:%02d" % s for s in (0, 8)] + ["2026:12:22 12:%02d:00" % m for m in (1, 9, 40)] + ["2026:12:28 18:0%d:00" % m for m in range(4)]
for i, t in enumerate(times):
    data = open(sys.argv[1 + i % (len(sys.argv) - 1)], "rb").read()
    head = re.sub(rb"20\d\d:\d\d:\d\d \d\d:\d\d:\d\d", t.encode(), data[:200000])
    if i in (1, 5, 8, 11): # some held upright: the camera only says so in its orientation tag
        for tag, six in ((b"\x12\x01\x03\x00\x01\x00\x00\x00", b"\x06\x00"), (b"\x01\x12\x00\x03\x00\x00\x00\x01", b"\x00\x06")):
            at = head.find(tag)
            if at > 0: head = head[:at + 8] + six + head[at + 10:]; break
    open(f"{roll}/R{101 + i:07}.JPG", "wb").write(head + data[200000:])
