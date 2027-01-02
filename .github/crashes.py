"""Prints the important part of every crash report the app left on this machine."""
import glob, json, os

reports = sorted(set(glob.glob(os.path.expanduser("~/Library/Logs/DiagnosticReports/**/PocketStudio*.ips"), recursive=True)))
print(len(reports), "crash reports")
for path in reports:
    with open(path) as f:
        head, body = f.readline(), f.read()
    try:
        r = json.loads(body)
    except ValueError:
        print(path, head, body[:3000]); continue
    print("\n=== CRASH", os.path.basename(path), r.get("procLaunch"), "->", r.get("captureTime"))
    for key in ("exception", "termination", "asi", "lastExceptionBacktrace"):
        if key in r and key != "lastExceptionBacktrace": print("CRASH", key, json.dumps(r[key])[:1500])
    images = r.get("usedImages", [])
    def show(frames):
        for f in frames[:45]:
            i = f.get("imageIndex", -1)
            image = images[i].get("name", "?") if 0 <= i < len(images) else "?"
            print("CRASH   ", image, f.get("symbol", hex(f.get("imageOffset", 0)))[:160], f.get("sourceFile", ""), f.get("sourceLine", ""))
    if "lastExceptionBacktrace" in r: print("CRASH thrown from"); show(r["lastExceptionBacktrace"])
    for n, t in enumerate(r.get("threads", [])):
        if t.get("triggered") or n == 0:
            print("CRASH thread", n, t.get("queue", t.get("name", "")), "(crashed)" if t.get("triggered") else ""); show(t["frames"])
