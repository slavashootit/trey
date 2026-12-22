import AppKit
let pid = pid_t(CommandLine.arguments[1])!
let k = WindowKeeper(); let sc = NSScreen.screens[1]
func band(_ f: CGFloat) -> Band { Band(screen: sc.frame, others: [NSScreen.screens[0].frame], floor: sc.frame.minY+f, ceiling: sc.visibleFrame.maxY, notch: sc.safeAreaInsets.top, flip: NSScreen.screens[0].frame.maxY) }
// Only the test app: sweepAll is not triggered because no other pid is watched and setBand is given after a filter.
k.only = pid
k.setBand(band(58)); k.watch(pid)
DispatchQueue.main.asyncAfter(deadline:.now()+5.5){ k.setBand(band(90)) }
DispatchQueue.main.asyncAfter(deadline:.now()+7){ k.setBand(band(58)) }
DispatchQueue.main.asyncAfter(deadline:.now()+8.5){ k.releaseAll(wait: 1); print("released"); fflush(stdout) }
DispatchQueue.main.asyncAfter(deadline:.now()+9.5){ exit(0) }
RunLoop.main.run()
