import AppKit
let app = NSApplication.shared; app.setActivationPolicy(.regular)
let v = NSScreen.screens[1].visibleFrame
let w = NSWindow(contentRect: NSRect(x:v.minX+200,y:v.minY+200,width:600,height:400), styleMask: [.titled,.resizable,.closable], backing: .buffered, defer: false)
w.title="full"; w.collectionBehavior=[.fullScreenPrimary]; w.backgroundColor = .black; w.isReleasedWhenClosed=false; w.setFrame(NSRect(x:v.minX+200,y:v.minY+200,width:600,height:400), display:true); w.orderFrontRegardless()
func at(_ t:Double,_ f:@escaping()->Void){ DispatchQueue.main.asyncAfter(deadline:.now()+t,execute:f) }
at(1){ w.setFrame(v, display:true) }      // zoomed: must NOT count
at(2.5){ w.toggleFullScreen(nil) }
at(6){ w.toggleFullScreen(nil) }
at(8.5){ exit(0) }
app.run()
