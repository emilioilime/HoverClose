import AppKit
import ApplicationServices
func attr(_ n: AXUIElement,_ k: String)->CFTypeRef? { var v:CFTypeRef?; AXUIElementCopyAttributeValue(n,k as CFString,&v);return v }
func str(_ n:AXUIElement,_ k:String)->String {attr(n,k) as? String ?? ""}
for app in NSWorkspace.shared.runningApplications where app.bundleIdentifier == "com.netease.uuremote" {
 let a=AXUIElementCreateApplication(app.processIdentifier); AXUIElementSetMessagingTimeout(a,0.1)
 print("UU pid=\(app.processIdentifier) policy=\(app.activationPolicy.rawValue)")
 for (i,w) in (attr(a,kAXWindowsAttribute) as? [AXUIElement] ?? []).enumerated() {
  var keys: CFArray?; AXUIElementCopyAttributeNames(w,&keys)
  var actions: CFArray?; AXUIElementCopyActionNames(w,&actions)
  print("window \(i) role=\(str(w,kAXRoleAttribute)) subrole=\(str(w,kAXSubroleAttribute)) titleLength=\(str(w,kAXTitleAttribute).count) keys=\(String(describing:keys)) actions=\(String(describing:actions))")
  if let b=attr(w,kAXCloseButtonAttribute), CFGetTypeID(b)==AXUIElementGetTypeID() {
   let button=b as! AXUIElement; var actions:CFArray?; AXUIElementCopyActionNames(button,&actions)
   print("close button enabled=\(String(describing:attr(button,kAXEnabledAttribute))) actions=\(String(describing:actions))")
  } else { print("no AXCloseButton") }
 }
}

for app in NSWorkspace.shared.runningApplications where app.bundleIdentifier == "com.apple.WindowManager" {
 let a=AXUIElementCreateApplication(app.processIdentifier)
 for display in attr(a,kAXChildrenAttribute) as? [AXUIElement] ?? [] {
  for node in attr(display,kAXChildrenAttribute) as? [AXUIElement] ?? [] where str(node,kAXIdentifierAttribute).hasPrefix("com.netease.uuremote.space.") {
   var names:CFArray?; AXUIElementCopyAttributeNames(node,&names)
   print("UU thumbnail titleLength=\(str(node,kAXTitleAttribute).count) titleExists=\(attr(node,kAXTitleAttribute) != nil) attributes=\(String(describing:names))")
   for app in NSWorkspace.shared.runningApplications where app.bundleIdentifier == "com.netease.uuremote" {
    for (i,w) in (attr(AXUIElementCreateApplication(app.processIdentifier),kAXWindowsAttribute) as? [AXUIElement] ?? []).enumerated() {
      print("match window \(i): \(str(w,kAXTitleAttribute)==str(node,kAXTitleAttribute))")
    }
   }
  }
 }
}
