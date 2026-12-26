import CryptoKit
import Flutter
import PDFKit
import UIKit

private struct PageLayout {
    let box: CGRect
    let rotation: Int
    let expandable: Bool
    var size: CGSize { rotation % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width) }

    init(_ page: PDFPage) throws {
        box = page.bounds(for: .cropBox)
        rotation = (page.rotation % 360 + 360) % 360
        expandable = box == page.bounds(for: .mediaBox)
        guard [0,90,180,270].contains(rotation), box.width.isFinite, box.height.isFinite,
              box.width > 0, box.height > 0 else { throw NativeFailure.invalid("无效的 PDF 页面尺寸") }
    }

    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        let u: CGFloat, v: CGFloat
        switch rotation {
        case 90: (u,v) = (y,x)
        case 180: (u,v) = (1-x,y)
        case 270: (u,v) = (1-y,1-x)
        default: (u,v) = (x,1-y)
        }
        return CGPoint(x: box.minX + u * box.width, y: box.minY + v * box.height)
    }

    func normalized(_ p: CGPoint) -> [CGFloat] {
        let u = (p.x-box.minX)/box.width, v = (p.y-box.minY)/box.height
        switch rotation {
        case 90: return [v,u]
        case 180: return [1-u,v]
        case 270: return [1-v,1-u]
        default: return [u,1-v]
        }
    }

    func expanded(_ percent: Int) -> CGRect {
        let delta = size.width * CGFloat(percent) / 100
        return CGRect(x: box.minX - (rotation == 180 ? delta : 0),
                      y: box.minY - (rotation == 270 ? delta : 0),
                      width: box.width + (rotation % 180 == 0 ? delta : 0),
                      height: box.height + (rotation % 180 == 0 ? 0 : delta))
    }
}

// Keep the editable /InkList. PDFKit asks the annotation for its
// appearance when serializing a newly created annotation.
private final class PressureInk: PDFAnnotation {
    var samples: [CGPoint] = []
    var pressure: [CGFloat] = []
    var square = false

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        guard samples.count > 1, pressure.count == samples.count, let border = border else {
            super.draw(with: box, in: context)
            return
        }
        context.saveGState()
        defer { context.restoreGState() }
        context.setStrokeColor(color.cgColor)
        context.setLineCap(square ? .square : .round)
        context.setLineJoin(.round)
        for i in 1..<samples.count {
            let p = pressure[i-1] + pressure[i]
            context.setLineWidth(border.lineWidth * (0.35 + 0.325 * p))
            context.move(to: samples[i-1])
            context.addLine(to: samples[i])
            context.strokePath()
        }
    }
}

final class IosPdfNotes {
    private let queue = OperationQueue()
    private var requests = [Int: BlockOperation]()

    init() { queue.maxConcurrentOperationCount = 1 }

    func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        guard let args = call.arguments as? [String: Any], let id = args["requestId"] as? Int else {
            result(FlutterError(code: "pdf", message: "缺少 PDF 请求标识", details: nil)); return
        }
        if call.method == "cancelPDFNotes" { requests[id]?.cancel(); result(nil); return }
        let operation = BlockOperation()
        var outcome: Any = FlutterError(code: "cancelled", message: "PDF 操作已取消", details: nil)
        operation.addExecutionBlock { [weak operation] in
            guard let operation else { return }
            do {
                outcome = try self.run(args) { if operation.isCancelled { throw CancellationError() } }
            } catch {
                outcome = FlutterError(code: "pdf", message: error.localizedDescription, details: nil)
            }
        }
        requests[id] = operation
        operation.completionBlock = {
            DispatchQueue.main.async {
                self.requests[id] = nil
                result(outcome)
            }
        }
        queue.addOperation(operation)
    }

    private func digest(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 65536), !data.isEmpty { hash.update(data: data) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func run(_ args: [String: Any], check: () throws -> Void) throws -> Any {
        guard let op = args["op"] as? String, let source = args["source"] as? String else {
            throw NativeFailure.invalid("无效的 PDF 操作")
        }
        let file = URL(fileURLWithPath: source).resolvingSymlinksInPath()
        let edit = args["edit"] as? [String: Any] ?? [:]
        let doc = try StudyPDF.open(file)
        if op == "render" || op == "navigation" {
            let tmp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            guard file.lastPathComponent == "opening.pdf", file.path.hasPrefix(tmp.path + "/coursive-pdf-view-") else {
                throw NativeFailure.invalid("无效的 PDF 工作副本")
            }
            if op == "navigation" { return try navigate(doc, edit, check: check) }
            guard let n = args["page"] as? Int, (1...doc.pageCount).contains(n), let page = doc.page(at: n-1) else { throw NativeFailure.limit }
            let marks = page.annotations
            for i in Set(edit["hidden"] as? [Int] ?? []) where marks.indices.contains(i) { page.removeAnnotation(marks[i]) }
            let size = try PageLayout(page).size
            let scale = min(2, 1400 / max(size.width,size.height))
            let image = page.thumbnail(of: CGSize(width: max(1,size.width*scale), height: max(1,size.height*scale)), for: .cropBox)
            guard let bytes = image.pngData() else { throw NativeFailure.invalid("PDF 渲染失败") }
            try check()
            return FlutterStandardTypedData(bytes: bytes)
        }
        guard let output = args["output"] as? String else { throw NativeFailure.invalid("缺少批注文件名") }
        let dest = URL(fileURLWithPath: output).resolvingSymlinksInPath()
        let library = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: false).appendingPathComponent("Coursive").resolvingSymlinksInPath()
        guard dest != file, dest.path.hasPrefix(library.path + "/"), dest.deletingLastPathComponent().lastPathComponent == "courseware",
              file.path.hasPrefix(library.path + "/"), dest.pathExtension.lowercased() == "pdf" else { throw NativeFailure.invalid("批注路径无效") }
        let original = try digest(file)
        let exists = FileManager.default.fileExists(atPath: dest.path)
        let revision = exists ? try digest(dest) : ""
        let working = exists ? try StudyPDF.open(dest) : doc
        let old = Int(PDFWorkingCopy.value(working, key: "CoursiveRightMargin") ?? "0") ?? 0
        guard !exists || (PDFWorkingCopy.value(working, key: "CoursiveSourceSHA256") == original && doc.pageCount == working.pageCount) else {
            throw NativeFailure.invalid("同名批注文件与原件不匹配")
        }
        var layouts = [PageLayout]()
        for index in 0..<doc.pageCount {
            guard let page = doc.page(at: index) else { throw NativeFailure.invalid("PDF 页面无效") }
            layouts.append(try PageLayout(page))
        }
        let canExpand = layouts.allSatisfy(\.expandable)
        if op == "info" || op == "open" {
            var strokes = [[String: Any]]()
            for (i, layout) in layouts.enumerated() {
                try check()
                for (j, mark) in (working.page(at: i)?.annotations ?? []).enumerated() where managed(mark) {
                    for path in mark.paths ?? [] {
                        var points = [[CGFloat]]()
                        path.cgPath.applyWithBlock { element in
                            let e = element.pointee
                            guard [.moveToPoint, .addLineToPoint].contains(e.type) else { return }
                            points.append(layout.normalized(CGPoint(x: e.points[0].x + mark.bounds.minX, y: e.points[0].y + mark.bounds.minY)))
                        }
                        let id=(mark.value(forAnnotationKey:PDFAnnotationKey(rawValue:"/NM")) as? String)?.replacingOccurrences(of:"coursive:",with:"") ?? "pdf-\(i)-\(j)"
                        strokes.append(["page": i+1, "index": j, "points": points,
                                        "id":id,"gesture":mark.value(forAnnotationKey:PDFAnnotationKey(rawValue:"/CoursiveGesture")) as? String ?? id,
                                        "pressure":mark.value(forAnnotationKey:PDFAnnotationKey(rawValue:"/CoursivePressure")) as? [NSNumber] ?? [], "argb": attribute(mark,"CoursiveARGB") ?? 0xff1f3b91,
                                        "width": attribute(mark,"CoursiveWidth") ?? 0.003, "square": attribute(mark,"CoursiveSquare")?.boolValue ?? false,
                                        "marker": attribute(mark,"CoursiveMarker")?.boolValue ?? false])
                    }
                }
            }
            return ["ink": strokes, "revision": revision, "margin": old, "canExpand": canExpand,
                    "sizes": layouts.map { [$0.size.width,$0.size.height] }] as [String: Any]
        }
        guard op == "save", edit["revision"] as? String == revision, let newMargin = edit["margin"] as? Int,
              [0,25,50].contains(newMargin), newMargin >= old, newMargin == old || canExpand,
              let strokes = edit["strokes"] as? [[String: Any]] else { throw NativeFailure.invalid("批注版本或边距已变更") }
        for (i, layout) in layouts.enumerated() {
            try check()
            guard let page = working.page(at: i) else { throw NativeFailure.invalid("PDF 页面无效") }
            if newMargin != old {
                page.setBounds(layout.expanded(newMargin), for: .mediaBox)
                page.setBounds(layout.expanded(newMargin), for: .cropBox)
            }
            let ids=Set((edit["strokes"] as? [[String:Any]] ?? []).compactMap { $0["id"] as? String }.map { "coursive:"+$0 })
            for mark in page.annotations where managed(mark) {
                let name=mark.value(forAnnotationKey:PDFAnnotationKey(rawValue:"/NM")) as? String ?? ""
                if edit["replaceInk"] as? Bool == true || ids.contains(name) { page.removeAnnotation(mark) }
            }
        }
        for stroke in strokes {
            guard let n = stroke["page"] as? Int, (1...doc.pageCount).contains(n), let page = working.page(at: n-1) else { throw NativeFailure.limit }
            try ink(stroke, on: page, layout: layouts[n-1], margin: newMargin)
        }
        let temp = dest.deletingLastPathComponent().appendingPathComponent(".coursive-\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: temp) }
        guard working.write(to: temp), try StudyPDF.open(temp).pageCount == layouts.count else { throw NativeFailure.invalid("批注文件保存失败") }
        try PDFWorkingCopy.stamp(temp, origin: original, margin: newMargin)
        let verified = try StudyPDF.open(temp)
        guard PDFWorkingCopy.value(verified, key: "CoursiveSourceSHA256") == original else { throw NativeFailure.invalid("PDF 批注未通过验证") }
        let updated = try digest(temp)
        try check()
        let current = FileManager.default.fileExists(atPath: dest.path) ? try digest(dest) : ""
        guard current == revision else { throw NativeFailure.invalid("批注文件已被修改") }
        guard rename(temp.path, dest.path) == 0 else { throw NativeFailure.invalid("无法替换批注文件") }
        return ["revision": updated]
    }

    private func attribute(_ mark: PDFAnnotation, _ name: String) -> NSNumber? {
        mark.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/"+name)) as? NSNumber
    }

    private func managed(_ mark: PDFAnnotation) -> Bool { attribute(mark,"CoursiveInk")?.intValue == 1 }

    private func ink(_ stroke: [String: Any], on page: PDFPage, layout: PageLayout, margin: Int) throws {
        guard let pairs = stroke["points"] as? [[CGFloat]], !pairs.isEmpty, let argb = stroke["argb"] as? UInt32,
              let width = stroke["width"] as? CGFloat, width.isFinite, width > 0 else { throw NativeFailure.invalid("无效的笔迹") }
        let points = try pairs.map { pair -> CGPoint in
            guard pair.count == 2, (0...1+CGFloat(margin)/100).contains(pair[0]), (0...1).contains(pair[1]) else { throw NativeFailure.invalid("笔迹超出页面") }
            return layout.point(pair[0],pair[1])
        }
        let bounds = layout.expanded(margin)
        let mark = PressureInk(bounds: bounds, forType: .ink, withProperties: nil)
        if let id=stroke["id"] as? String {
            mark.setValue("coursive:"+id, forAnnotationKey:PDFAnnotationKey(rawValue:"/NM"))
            mark.setValue(stroke["gesture"] as? String ?? id, forAnnotationKey:PDFAnnotationKey(rawValue:"/CoursiveGesture"))
        }
        if let pressure=stroke["pressure"] as? [NSNumber], pressure.count==pairs.count {
            if stroke["marker"] as? Bool != true {
                mark.samples = points
                mark.square = stroke["square"] as? Bool ?? false
                mark.pressure = pressure.map { CGFloat(min(1, max(0, $0.doubleValue))) }
            }
            mark.setValue(pressure, forAnnotationKey:PDFAnnotationKey(rawValue:"/CoursivePressure"))
        }
        let path = UIBezierPath()
        for (i,p) in points.enumerated() {
            let relative = CGPoint(x: p.x - bounds.minX, y: p.y - bounds.minY)
            if i == 0 { path.move(to: relative) } else { path.addLine(to: relative) }
        }
        if points.count == 1 { path.addLine(to: CGPoint(x: path.currentPoint.x + 0.05, y: path.currentPoint.y + 0.05)) }
        mark.add(path)
        let border = PDFBorder()
        border.lineWidth = layout.size.width * width
        mark.border = border
        mark.color = UIColor(red: CGFloat((argb >> 16) & 255)/255, green: CGFloat((argb >> 8) & 255)/255,
                             blue: CGFloat(argb & 255)/255, alpha: CGFloat(argb >> 24)/255)
        let props: [String: NSNumber] = ["CoursiveInk":1, "CoursiveARGB": NSNumber(value:argb), "CoursiveWidth": NSNumber(value:Double(width)),
                                         "CoursiveSquare": NSNumber(value:stroke["square"] as? Bool ?? false),
                                         "CoursiveMarker": NSNumber(value:stroke["marker"] as? Bool ?? false)]
        for (key,value) in props { mark.setValue(value, forAnnotationKey: PDFAnnotationKey(rawValue: "/"+key)) }
        page.addAnnotation(mark)
    }

    private func navigate(_ doc: PDFDocument, _ edit: [String: Any], check: () throws -> Void) throws -> [String: Any] {
        let query = (edit["query"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var items = [[String: Any]]()
        if query.isEmpty {
            var visited = Set<ObjectIdentifier>()
            func walk(_ node: PDFOutline) throws {
                try check()
                guard visited.count < 500, visited.insert(ObjectIdentifier(node)).inserted else { return }
                if let page = node.destination?.page, let label = node.label {
                    items.append(["page": doc.index(for: page)+1, "title": String(label.prefix(200))])
                }
                for i in 0..<node.numberOfChildren where visited.count < 500 {
                    if let child = node.child(at: i) { try walk(child) }
                }
            }
            if let root = doc.outlineRoot { try walk(root) }
            return ["items": items, "next": 0]
        }
        let first = edit["from"] as? Int ?? 1
        guard (1...doc.pageCount).contains(first), query.utf16.count <= 200 else { throw NativeFailure.limit }
        let last = min(doc.pageCount, first+15)
        for n in first...last {
            try check()
            let text = doc.page(at: n-1)?.string ?? ""
            if let match = text.range(of: query, options: .caseInsensitive) {
                let start = text.index(match.lowerBound, offsetBy: -36, limitedBy: text.startIndex) ?? text.startIndex
                let end = text.index(match.upperBound, offsetBy: 60, limitedBy: text.endIndex) ?? text.endIndex
                items.append(["page": n, "title": String(text[start..<end]).replacingOccurrences(of: "\n", with: " ")])
            }
        }
        return ["items": items, "next": last < doc.pageCount ? last+1 : 0]
    }
}
