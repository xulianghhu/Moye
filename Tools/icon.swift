import AppKit

let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let green = NSColor(srgbRed: 0.09,green: 0.26,blue: 0.23,alpha: 1)
let ivory = NSColor(srgbRed: 0.99,green: 0.96,blue: 0.86,alpha: 1)
let red = NSColor(srgbRed: 0.74,green: 0.23,blue: 0.14,alpha: 1)
func rect(_ x: CGFloat,_ y: CGFloat,_ w: CGFloat,_ h: CGFloat,_ radius: CGFloat = 0) {
    NSBezierPath(roundedRect: CGRect(x:x,y:y,width:w,height:h), xRadius:radius, yRadius:radius).fill()
}
for size in [16,32,128,256,512] {
    for factor in [1,2] {
        let px = size*factor
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let context = NSGraphicsContext(bitmapImageRep: bitmap)!
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: CGFloat(px)/1024,y: CGFloat(px)/1024)
        green.setFill()
        rect(66,66,892,892,200)
        ivory.setFill()
        rect(228,164,563,690,19)
        green.setFill()
        rect(244,200,510,636,9)
        ivory.setFill()
        rect(222,226,69,15,7)
        rect(222,380,69,15,7)
        rect(222,628,69,15,7)
        rect(222,782,69,15,7)
        rect(507,425,174,337,3)
        let text = NSAttributedString(string: "墨\n葉", attributes: [
            .font: NSFont(name: "Songti SC Bold",size: 132) ?? NSFont.systemFont(ofSize: 132,weight: .medium),
            .foregroundColor:green
        ])
        text.draw(at: NSPoint(x: 594-text.size().width/2, y: 594-text.size().height/2))
        red.setFill()
        rect(577,278,105,105,9)
        ivory.setFill()
        rect(595,297,9,68); rect(651,297,9,68); rect(620,297,9,68); rect(595,352,62,8); rect(620,322,38,8)
        NSGraphicsContext.current = nil
        let name = "icon_\(size)x\(size)"+(factor == 2 ? "@2x" : "")+".png"
        try bitmap.representation(using: .png,properties: [:])!.write(to: dir.appendingPathComponent(name))
    }
}
