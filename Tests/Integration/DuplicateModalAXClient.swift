import AppKit
import ApplicationServices
import Foundation

@main struct DuplicateModalAXClient {
    static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var raw: CFTypeRef?
        return AXUIElementCopyAttributeValue(element,attribute as CFString,&raw) == .success ? raw : nil
    }
    static func get(_ element: AXUIElement, _ attribute: String) -> String {
        value(element,attribute) as? String ?? ""
    }
    static func list(_ element: AXUIElement, _ attribute: String) -> [AXUIElement] {
        value(element,attribute) as? [AXUIElement] ?? []
    }
    static func element(_ node: AXUIElement,_ attribute: String) -> AXUIElement? {
        guard let raw=value(node,attribute),CFGetTypeID(raw)==AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(raw,to:AXUIElement.self)
    }
    static func owns(_ node: AXUIElement,pid: pid_t)->Bool {
        var observed: pid_t=0
        return AXUIElementGetPid(node,&observed) == .success && observed == pid
    }
    static func info(_ node: AXUIElement)->[String:String] {
        ["role":get(node,"AXRole"),"identifier":get(node,"AXIdentifier"),
         "title":get(node,"AXTitle"),"label":get(node,"AXDescription"),
         "value":get(node,"AXValue")]
    }
    static func frame(_ node: AXUIElement)->[String:Double]? {
        guard let rawPosition=value(node,"AXPosition"),let rawSize=value(node,"AXSize"),
              CFGetTypeID(rawPosition)==AXValueGetTypeID(),CFGetTypeID(rawSize)==AXValueGetTypeID() else {return nil}
        let axPosition=unsafeBitCast(rawPosition,to:AXValue.self),axSize=unsafeBitCast(rawSize,to:AXValue.self)
        var position=CGPoint.zero,size=CGSize.zero
        guard AXValueGetType(axPosition) == .cgPoint,AXValueGetType(axSize) == .cgSize,
              AXValueGetValue(axPosition,.cgPoint,&position),AXValueGetValue(axSize,.cgSize,&size),
              position.x.isFinite,position.y.isFinite,size.width.isFinite,size.height.isFinite,size.width>0,size.height>0 else {return nil}
        return ["x":Double(position.x),"y":Double(position.y),"width":Double(size.width),"height":Double(size.height)]
    }
    static func matches(_ info:[String:String],role:String,label:String,identifier:String)->Bool {
        let text=[info["title"],info["label"],info["value"]].compactMap{$0}.contains(label)
        let id = !identifier.isEmpty && info["identifier"] == identifier
        return info["role"] == role && (text || id)
    }
    static func report(_ value:[String:Any]) {
        let bytes=(try? JSONSerialization.data(withJSONObject:value,options:[.sortedKeys])) ?? Data("{}".utf8)
        FileHandle.standardOutput.write(bytes+Data([10]))
    }
    static func appendUnique(_ node:AXUIElement, to values:inout [AXUIElement]) {
        if !values.contains(where:{CFEqual($0,node)}) {values.append(node)}
    }
    @MainActor static func main() throws {
        let args=CommandLine.arguments
        if args.count==2 && args[1]=="--trust-only" {
            report(["status":AXIsProcessTrusted() ? "trusted":"permission_unavailable"]);return
        }
        guard AXIsProcessTrusted() else {report(["status":"permission_unavailable"]);return}
        guard args.count==2,
              let request=try JSONSerialization.jsonObject(with:Data(contentsOf:URL(fileURLWithPath:args[1]))) as? [String:Any],
              let rawPID=request["pid"] as? Int,rawPID>0,rawPID<=Int(Int32.max),
              let bundle=request["bundle"] as? String,bundle.hasPrefix("com.zel0th.Folio.DuplicateModalProbe."),
              NSRunningApplication(processIdentifier:pid_t(rawPID))?.bundleIdentifier == bundle,
              let targets=request["targets"] as? [[String:Any]],(1...3).contains(targets.count) else {
            report(["status":"invalid_fixture_request"]);return
        }
        let pid=pid_t(rawPID),app=AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app,5)
        // Discover the actual modal first. Do NOT walk the grouped library
        // behind it: only top-level window children / explicit AXSheets.
        var windows:[AXUIElement]=[]
        if let focused=element(app,"AXFocusedWindow"),owns(focused,pid:pid) {appendUnique(focused,to:&windows)}
        for window in list(app,"AXWindows").prefix(8) where owns(window,pid:pid) {appendUnique(window,to:&windows)}
        var sheets:[AXUIElement]=[]
        for window in windows {
            if get(window,"AXRole")=="AXSheet" {appendUnique(window,to:&sheets)}
            for child in (list(window,"AXSheets")+Array(list(window,"AXChildren").prefix(16))) where owns(child,pid:pid) {
                if get(child,"AXRole")=="AXSheet" {appendUnique(child,to:&sheets)}
            }
        }
        if sheets.isEmpty {
            report(["status":"sheet_not_found","window_count":windows.count]);return
        }
        // A single attached test modal is expected. Never pick a different
        // window silently, even from the same isolated process.
        guard sheets.count==1 else {report(["status":"ambiguous_fixture_sheets","count":sheets.count]);return}
        let sheet=sheets[0]
        var queue:[(AXUIElement,Int)]=[(sheet,0)],visited:[AXUIElement]=[]
        var discovered:[(AXUIElement,[String:String],[String:Double]?)]=[]
        let limit=64
        while !queue.isEmpty && visited.count<limit {
            let (node,depth)=queue.removeFirst()
            guard owns(node,pid:pid),!visited.contains(where:{CFEqual($0,node)}) else {continue}
            visited.append(node)
            discovered.append((node,info(node),frame(node)))
            if depth<8 {
                // Bound total enqueueing even if an OS accessibility bug
                // returns more nodes than expected; no unrelated app queried.
                let remaining=max(0,limit-visited.count-queue.count)
                for child in list(node,"AXChildren").prefix(remaining) where owns(child,pid:pid) {
                    queue.append((child,depth+1))
                }
            }
        }
        var rows:[[String:Any]]=[]
        for target in targets {
            guard let tag=target["tag"] as? String,let role=target["role"] as? String,
                  let label=target["label"] as? String,let identifier=target["identifier"] as? String else {
                report(["status":"invalid_fixture_target"]);return
            }
            let found=discovered.filter{matches($0.1,role:role,label:label,identifier:identifier) && $0.2 != nil}
            if found.count != 1 {
                rows.append(["tag":tag,"discovered":false,"hit_verified":false,"matching_frames":found.count,
                             "expected_role":role,"expected_label":label,"expected_identifier":identifier])
                // Continue to independently discover and hit real buttons,
                // even if static text is exposed only as an AXGroup.
                continue
            }
            let (node,details,maybeFrame)=found[0]
            guard let f=maybeFrame,let x=f["x"],let y=f["y"],let w=f["width"],let h=f["height"] else {continue}
            var hit:AXUIElement?
            let code=AXUIElementCopyElementAtPosition(app,Float(x+w/2),Float(y+h/2),&hit)
            var verified=false,hitDetails:[[String:String]]=[]
            if code == .success {
                var current=hit
                for _ in 0..<4 {
                    guard let element=current,owns(element,pid:pid) else {break}
                    let observed=info(element);hitDetails.append(observed)
                    if matches(observed,role:role,label:label,identifier:identifier) {verified=true;break}
                    current=self.element(element,"AXParent")
                }
            }
            rows.append(["tag":tag,"discovered":true,"frame":f,"discovery_identity":details,
                         "same_leaf":hit.map{CFEqual($0,node)} ?? false,
                         "hit_code":code.rawValue,"hit_verified":verified,"hit_elements":hitDetails])
        }
        let allDiscovered=rows.count==targets.count && rows.allSatisfy{($0["discovered"] as? Bool)==true}
        let allHits=allDiscovered && rows.allSatisfy{($0["hit_verified"] as? Bool)==true}
        let summary:[[String:Any]]=discovered.map{(_,details,rect) in
            ["identity":details,"frame":rect as Any? ?? NSNull()]
        }
        report(["status":allHits ? "trusted_hits_verified":"trusted_partial_or_mismatch",
                "all_descendants_discovered":allDiscovered,"nodes_examined":visited.count,
                "sheet_descendants":summary,"targets":rows])
    }
}
