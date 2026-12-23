import AppKit
import UniformTypeIdentifiers

/// 模板与可选搜索框均使用原图左上角为原点的像素坐标。
struct RecognitionTemplateAsset {
    /// 未缩放的参考图片。
    let image: CGImage
    /// Recognition 对象名，同时作为导出的子目录与图片文件名。
    var name: String
    /// 按原版默认匹配度初始化。
    var threshold = 0.8
    /// 模板原始像素选区。
    var selection: CGRect?
    /// 自定义搜索框留空时沿用原版四边各扩展 10 像素的规则。
    var search: CGRect?

    /// 显示和保存时使用相同的画布边界。
    var bounds: CGRect { CGRect(x: 0, y: 0, width: image.width, height: image.height) }

    /// 拖动允许反向框选，裁掉溢出部分，向外取整包含边缘像素。
    func rectangle(from start: CGPoint, to end: CGPoint, canvas: CGSize) -> CGRect? {
        guard canvas.width > 0, canvas.height > 0, start.x != end.x, start.y != end.y else { return nil }
        let rect = CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y)
            .standardized.applying(CGAffineTransform(scaleX: bounds.width / canvas.width, y: bounds.height / canvas.height))
            .integral.intersection(bounds)
        return rect.isEmpty ? nil : rect
    }

    /// 自定义框即实际搜索范围，无自定义框则按原版默认扩展后裁切。
    var effectiveSearch: CGRect? {
        search ?? selection?.insetBy(dx: -10, dy: -10).intersection(bounds)
    }

    /// 去除首尾空白，不允许借用路径字符写出目标目录。
    var objectName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// 对照 Windows 素材服务，保证选区、阈值与可搜索范围有效。
    var problem: String? {
        guard let selection, !selection.isEmpty, bounds.contains(selection), selection == selection.integral
        else { return "请在图片上拖出模板选区。" }
        guard let region = effectiveSearch, bounds.contains(region), region == region.integral,
              region.width >= selection.width, region.height >= selection.height
        else { return "搜索区域的宽和高都不能小于模板。" }
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        guard !objectName.isEmpty, !objectName.hasPrefix("."), !objectName.hasSuffix("."),
              objectName.rangeOfCharacter(from: forbidden) == nil else { return "请填写不含路径或特殊符号的模板名称。" }
        guard (0...1).contains(threshold) else { return "匹配阈值应在 0 到 1 之间。" }
        return nil
    }

    /// 生成与原版 RecognitionTemplateAssetService 相同的参考画布与矩形表达式。
    private func configuration(for selection: CGRect, file: String) throws -> Data {
        func rect(_ r: CGRect) -> String {
            "rect(\(Int(r.minX)), \(Int(r.minY)), \(Int(r.width)), \(Int(r.height)))"
        }
        var item: [String: Any] = [
            "type": "TemplateMatch", "template": file,
            "reference": ["size": [image.width, image.height], "bbox": rect(selection)] as [String: Any]
        ]
        if threshold != 0.8 { item["threshold"] = threshold }
        if let search { item["search"] = ["box": rect(search), "expand": [0, 0]] as [String: Any] }
        return try JSONSerialization.data(withJSONObject: ["version": 1, "objects": [objectName: item]],
                                          options: [.prettyPrinted, .sortedKeys])
    }

    /// 先在同卷临时目录写完两个文件，再整体移入新目录，保留用户原有图片和配置。
    func export(to folder: URL) throws -> URL {
        if let problem { throw failure(problem) }
        guard let selection, let cropped = image.cropping(to: selection) else { throw failure("无法裁剪当前选区。") }
        let files = FileManager.default
        let destination = folder.appending(path: objectName, directoryHint: .isDirectory)
        guard !files.fileExists(atPath: destination.path) else { throw failure("已有同名文件或目录，请更改模板名称或导出位置。") }
        let temp = folder.appending(path: ".template-\(UUID().uuidString)", directoryHint: .isDirectory)
        try files.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: temp) }
        // 原版加载器使用固定回退目录，图像本身按实际像素裁剪，不重采样。
        let images = temp.appending(path: "1920x1080", directoryHint: .isDirectory)
        try files.createDirectory(at: images, withIntermediateDirectories: false)
        let file = objectName + ".png"
        guard let png = CGImageDestinationCreateWithURL(images.appending(path: file) as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw failure("无法创建模板图片。") }
        CGImageDestinationAddImage(png, cropped, nil)
        guard CGImageDestinationFinalize(png) else { throw failure("无法保存 PNG 图片。") }
        try configuration(for: selection, file: file).write(to: temp.appending(path: "Recognition.json"))
        try files.moveItem(at: temp, to: destination)
        return destination
    }

    /// 将验证和编码错误返回给编辑器。
    private func failure(_ message: String) -> NSError {
        NSError(domain: "BetterFI.RecognitionTemplate", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
