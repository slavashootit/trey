import AppKit
// An ordinary app with test windows on the given screen.
let app = NSApplication.shared; app.setActivationPolicy(.regular)
let sc = NSScreen.screens[1]
func win(_ r: NSRect, _ t: String, min: CGFloat = 50) -> NSWindow { let w = NSWindow(contentRect: r, styleMask: [.titled,.resizable,.closable,.miniaturizable], backing: .buffered, defer: false); w.title=t; w.setFrame(r, display:true); w.minSize=NSSize(width:100,height:min); w.isReleasedWhenClosed=false; w.orderFrontRegardless(); return w }
let v = sc.visibleFrame, b = sc.frame.minY
let ws = [win(NSRect(x:v.minX+20,y:b,width:300,height:v.maxY-b),"tall"), win(NSRect(x:v.minX+340,y:b+10,width:300,height:300),"low"), win(NSRect(x:v.minX+660,y:b+300,width:300,height:300),"fine"), win(NSRect(x:v.minX+980,y:b,width:300,height:v.maxY-b),"stubborn",min:v.maxY-b-20)]
func dump(_ t:String){ print(t, ws.map{"\($0.title) y=\(Int($0.frame.minY-b)) h=\(Int($0.frame.height))"}.joined(separator:" | ")); fflush(stdout) }
dump("start")
for t in stride(from: 1.0, through: 11, by: 1) { DispatchQueue.main.asyncAfter(deadline:.now()+t){ dump("t\(Int(t))") } }
var moves=0; NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: ws[3], queue:nil){_ in moves+=1}
DispatchQueue.main.asyncAfter(deadline:.now()+4){ ws[2].setFrameOrigin(NSPoint(x:ws[2].frame.minX,y:b-100)); }
DispatchQueue.main.asyncAfter(deadline:.now()+11.2){ print("stubborn resizes", moves); exit(0) }
app.run()
