import CoreGraphics
import Foundation
import ImageIO

/// 路线地图的离线图源。串行解码，避免快速缩放时同时展开多张大图。
actor MapRouteAtlas {
    /// 地图空间以向右、向下为正，等于游戏坐标取反。
    struct Tile: Sendable {
        /// 仅保留全图缩略图和当前视口的合成图。
        let image: CGImage
        /// 图像在地图中的范围，和屏幕缩放无关。
        let bounds: CGRect
    }

    /// 屏幕可见范围变化时更新细节，同一地图内复用图层索引。
    struct Viewport: Equatable, Sendable {
        /// 请求所属地图。
        let scene: MapRouteScene
        /// 可见的地图坐标范围。
        let bounds: CGRect
        /// 每个地图单位对应的物理像素数，包含 Retina 倍率。
        let density: Double
    }

    /// 读取与地图定位器相同的资源清单。
    private struct Entry: Decodable {
        /// 本地资源文件名的前缀。
        let LayerId: String
        /// 楼层，只有地面层可由平面路线确定。
        let Floor: Int
        /// 每个地图单位对应的原始灰度图像素数。
        let Scale: Double
        /// 左上角游戏横坐标。
        let Left: Double
        /// 左上角游戏纵坐标。
        let Top: Double
    }

    /// 索引中只存图片的位置和尺寸，不持有解码后的整张贴图。
    private struct Layer {
        /// 亮度细节或原始彩色 PNG。
        let source: URL
        /// 与灰度图配套的低分辨率彩色图。
        let color: URL?
        /// 原图覆盖的地图范围。
        let bounds: CGRect
        /// 城区图层最后绘制。
        let city: Bool
    }

    /// 当前已建立索引的地图。
    private var scene: MapRouteScene?
    /// 按照底图、地表补丁、城区的顺序叠放。
    private var layers: [Layer] = []

    /// 在低分辨率资源上绘制预览，避免解码一整张高分辨率导航贴图。
    func overview(_ map: MapRouteScene) -> Tile? {
        scene = nil
        layers = []
        let file: String
        let origin: CGPoint
        let scale: Double
        switch map {
        case .teyvat: (file, origin, scale) = ("Teyvat_0_256", CGPoint(x: 16384, y: 12288), 0.25)
        case .chasm, .enkanomiya, .sacredMountain, .templeOfSpace:
            (file, origin, scale) = (map.rawValue + "_0_1024", CGPoint(x: 2048, y: 2048), 1)
        case .bygoneEras: (file, origin, scale) = ("SeaOfBygoneEras_0_1024", CGPoint(x: 6144, y: 3072), 1)
        case .moonCanon: return nil
        }
        guard let directory = Bundle.main.resourceURL?.appending(path: "Recognition/MapAssets/\(map.rawValue)") else { return nil }
        let png = directory.appending(path: file + ".png")
        guard let size = dimensions(png), let source = CGImageSourceCreateWithURL(png as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceThumbnailMaxPixelSize: 2100, kCGImageSourceCreateThumbnailFromImageAlways: true
              ] as CFDictionary) else { return nil }
        let bounds = CGRect(x: -origin.x, y: -origin.y, width: size.width / scale, height: size.height / scale)
        if map == .teyvat {
            layers = surfaceLayers(directory)
        } else {
            // 独立地图已有原始彩色底图，近看直接按视口取原图。
            layers = [Layer(source: png, color: nil, bounds: bounds, city: false)]
        }
        scene = map
        return Tile(image: image, bounds: bounds)
    }

    /// 按贴图实际尺寸确定覆盖范围，忽略地下、室内及没有资源的图层。
    private func surfaceLayers(_ directory: URL) -> [Layer] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let prefixes = ["MapBack_", "Patch_", "City_"]
        var groups = [[Layer]](repeating: [], count: prefixes.count)
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let entries = try? JSONDecoder().decode([Entry].self, from: data) else { continue }
            for entry in entries where entry.Floor == 0 && entry.Scale > 0 {
                let id = entry.LayerId
                guard !id.contains("/"), let rank = prefixes.firstIndex(where: { id.hasPrefix($0) }) else { continue }
                let source = directory.appending(path: id + "_gray.webp")
                guard let size = dimensions(source) else { continue }
                let bounds = CGRect(x: -entry.Left, y: -entry.Top, width: size.width / entry.Scale, height: size.height / entry.Scale)
                groups[rank].append(Layer(source: source, color: directory.appending(path: id + "_color.webp"),
                                          bounds: bounds, city: id.hasPrefix("City_")))
            }
        }
        return groups.flatMap { $0 }
    }

    /// 只读取文件头即可筛选可见图层。
    private func dimensions(_ url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Double,
              let height = info[kCGImagePropertyPixelHeight] as? Double else { return nil }
        return CGSize(width: width, height: height)
    }

    /// 只合成视口内的部分。没有细节覆盖的地方透出全图。
    func detail(_ view: Viewport) -> Tile? {
        let rect = view.bounds
        guard !Task.isCancelled, scene == view.scene, !rect.isEmpty, rect.width.isFinite, rect.height.isFinite,
              view.density.isFinite, view.density > 0.10 else { return nil }
        let density = min(view.density, 3, 4096 / max(rect.width, rect.height))
        let width = max(1, Int(ceil(rect.width * density)))
        let height = max(1, Int(ceil(rect.height * density)))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.scaleBy(x: Double(width) / rect.width, y: Double(height) / rect.height)
        var drawn = false
        for layer in layers where layer.bounds.intersects(rect) {
            guard !Task.isCancelled else { return nil }
            if layer.city && view.density < 0.5 { continue }
            // 每次只展开一个区域，离开作用域立即释放大图。
            if draw(layer, in: rect, density: density, context: context) { drawn = true }
        }
        guard drawn, !Task.isCancelled, let image = context.makeImage() else { return nil }
        return Tile(image: image, bounds: rect)
    }

    /// 用独立作用域限制临时图像的生命周期。
    private nonisolated func draw(_ layer: Layer, in rect: CGRect, density: Double, context: CGContext) -> Bool {
        autoreleasepool {
            let destination = CGRect(x: layer.bounds.minX - rect.minX, y: rect.maxY - layer.bounds.maxY,
                                     width: layer.bounds.width, height: layer.bounds.height)
            context.setBlendMode(.normal)
            if let url = layer.color, let color = read(url) {
                // 两张贴图覆盖相同范围。用灰度原图恢复建筑、道路等亮度细节。
                context.draw(color, in: destination)
                // 缩远时彩色图已有足够像素，不再解码大幅灰度贴图。
                if density <= Double(color.width) / layer.bounds.width { return true }
                guard !Task.isCancelled, let source = read(layer.source) else { return true }
                context.setBlendMode(.luminosity)
                context.draw(source, in: destination)
            } else {
                guard let source = read(layer.source) else { return false }
                context.draw(source, in: destination)
            }
            return true
        }
    }

    /// WebP 边界的纯黑像素是空白区域，保留下层地图。
    private nonisolated func read(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        if url.pathExtension == "webp", image.colorSpace?.numberOfComponents == 3 {
            return image.copy(maskingColorComponents: [0, 2, 0, 2, 0, 2]) ?? image
        }
        return image
    }
}
