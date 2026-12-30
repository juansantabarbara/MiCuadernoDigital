import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins

guard let token = readLine(), !token.isEmpty else { exit(1) }
let filter = CIFilter.qrCodeGenerator()
filter.message = Data(token.utf8)
filter.correctionLevel = "M"
guard let image = filter.outputImage else { exit(2) }
let width = Int(image.extent.width)
let height = Int(image.extent.height)
var pixels = [UInt8](repeating: 0, count: width * height * 4)
let context = CIContext(options: [.useSoftwareRenderer: true])
pixels.withUnsafeMutableBytes { bytes in
    context.render(image, toBitmap: bytes.baseAddress!, rowBytes: width * 4,
                   bounds: image.extent, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
}
// Normalize the coordinate orientation using the unique top-right finder.
func finderScore(_ originX: Int, _ originY: Int) -> Int {
    var score = 0
    for dy in 0..<7 {
        for dx in 0..<7 {
            let outer = dx == 0 || dy == 0 || dx == 6 || dy == 6
            let center = (2...4).contains(dx) && (2...4).contains(dy)
            let black = pixels[((originY+dy)*width+originX+dx)*4] < 128
            if black == (outer || center) { score += 1 }
        }
    }
    return score
}
let flip = width >= 7 && height >= 7 && finderScore(width-7, height-7) > finderScore(width-7, 0)
// ANSI black/white full cells with a four-module quiet zone.
for y in -4..<(height+4) {
    var line = ""
    for x in -4..<(width+4) {
        let dark = x >= 0 && x < width && y >= 0 && y < height && pixels[((flip ? height-1-y : y) * width + x) * 4] < 128
        line += dark ? "\u{001B}[40m  " : "\u{001B}[47m  "
    }
    print(line+"\u{001B}[0m")
}
