import Foundation
import ImageIO
import UniformTypeIdentifiers

let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let png = URL(fileURLWithPath: "Resources/InkLeaf.png")
guard let source = CGImageSourceCreateWithURL(png as CFURL,nil) else {
    fatalError("无法读取 \(png.path)")
}
for size in [16,32,128,256,512] {
    for factor in [1,2] {
        let pixels = size*factor
        let name = "icon_\(size)x\(size)"+(factor == 2 ? "@2x" : "")+".png"
        let file = dir.appendingPathComponent(name)
        if pixels == 1024 {
            try Data(contentsOf: png).write(to: file)
            continue
        }
        let options: [CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
                                       kCGImageSourceThumbnailMaxPixelSize:pixels]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary),
              image.width == pixels, image.height == pixels,
              let dest = CGImageDestinationCreateWithURL(file as CFURL,UTType.png.identifier as CFString,1,nil)
        else { fatalError("无法生成 \(name)") }
        CGImageDestinationAddImage(dest,image,nil)
        guard CGImageDestinationFinalize(dest) else { fatalError("无法写入 \(name)") }
    }
}
