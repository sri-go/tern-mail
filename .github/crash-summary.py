"""Prints why an app crashed, from one of macOS's .ips reports."""
import json, sys

report = json.loads(open(sys.argv[1]).read().split("\n", 1)[1])
print(report.get("captureTime"), report.get("exception"), report.get("termination"))
print(report.get("asi"), report.get("lastExceptionBacktrace") and "after an exception")
images = report["usedImages"]
for name, frames in (("exception", report.get("lastExceptionBacktrace") or []),
                     ("crashed thread", next((t["frames"] for t in report["threads"] if t.get("triggered")), []))):
    for frame in frames[:35]:
        print(f"  {name}: {images[frame['imageIndex']].get('name')} {frame.get('symbol', hex(frame['imageOffset']))} {frame.get('sourceFile', '')}:{frame.get('sourceLine', '')}")
