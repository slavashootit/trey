import AppKit
let k = WindowKeeper(); let sc = NSScreen.screens[1]
let b = Band(screen: sc.frame, others: [NSScreen.screens[0].frame], floor: sc.frame.minY+58, ceiling: sc.visibleFrame.maxY, notch: sc.safeAreaInsets.top, flip: NSScreen.screens[0].frame.maxY)
let t0=Date(); var last: Bool?
let t=Timer(timeInterval:0.25,repeats:true){_ in MainActor.assumeIsolated { k.checkFullscreen(b){ c in if c != last { last=c; print(String(format:"%.1f",Date().timeIntervalSince(t0)), c ? "COVERED":"free") } } } }
RunLoop.main.add(t,forMode:.common); DispatchQueue.main.asyncAfter(deadline:.now()+8.2){exit(0)}
RunLoop.main.run()
