import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// All geometry is authored at 1024 points. The icon has a transparent margin.
let destination = URL(fileURLWithPath: CommandLine.arguments[1])
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8,
                    bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 255) / 255,
            green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}
func round(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGPath {
    CGPath(roundedRect: CGRect(x:x,y:y,width:w,height:h),cornerWidth:r,cornerHeight:r,transform:nil)
}
func gradient(_ colors: [CGColor], _ stops: [CGFloat], from: CGPoint, to: CGPoint) {
    let g = CGGradient(colorsSpace:cs, colors:colors as CFArray, locations:stops)!
    ctx.drawLinearGradient(g,start:from,end:to,options:[.drawsBeforeStartLocation,.drawsAfterEndLocation])
}
func radial(_ center: CGPoint, _ radius: CGFloat, _ colors: [CGColor]) {
    let stops = [CGFloat(0), 0.52, 1]
    let g = CGGradient(colorsSpace:cs,colors:colors as CFArray,locations:stops)!
    ctx.drawRadialGradient(g,startCenter:center,startRadius:0,endCenter:center,endRadius:radius,options:[])
}
func fill(_ path: CGPath, _ c: CGColor) {
    ctx.addPath(path); ctx.setFillColor(c); ctx.fillPath()
}
func stroke(_ path: CGPath, _ c: CGColor, _ w: CGFloat) {
    ctx.addPath(path); ctx.setStrokeColor(c); ctx.setLineWidth(w); ctx.strokePath()
}

let tile = round(92,92,840,840,190)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width:0,height:-15), blur:32, color:color(0x000000,0.42))
fill(tile,color(0x111521))
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(tile); ctx.clip()
gradient([color(0x272D40),color(0x111524),color(0x090C13)],[0,0.52,1],
         from:CGPoint(x:190,y:940),to:CGPoint(x:780,y:80))
radial(CGPoint(x:210,y:570),400,[color(0x265A92,0.72),color(0x213B64,0.32),color(0x213B64,0)])
radial(CGPoint(x:800,y:480),410,[color(0x6945BB,0.68),color(0x382C68,0.36),color(0x382C68,0)])
// Broad, diffused light behind the island.
let outer = round(190,353,644,318,159)
ctx.saveGState()
ctx.setShadow(offset:.zero,blur:80,color:color(0x7463FF,0.6))
fill(outer,color(0x343757))
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(outer); ctx.clip()
gradient([color(0x70E0F6),color(0x5577DA),color(0xA88CFF)],[0,0.48,1],
         from:CGPoint(x:180,y:625),to:CGPoint(x:830,y:390))
ctx.restoreGState()
// A black, matte island inset; no glass highlight.
let inner = round(207,370,610,284,142)
fill(inner,color(0x080B12))
stroke(inner,color(0x0A1020),2)
// Center camera dot and compact playback-style waveform.
fill(round(353,485,54,54,27),color(0x72DDF7))
fill(round(485,494,36,36,18),color(0x343C4F))
let bars: [(CGFloat,CGFloat)] = [(616,62),(658,106),(700,76)]
for (x,h) in bars {
    fill(round(x,512-h/2,18,h,9),color(0xE0D9FF))
}
ctx.restoreGState()
stroke(round(94,94,836,836,188),color(0xFFFFFF,0.13),4)

let img = ctx.makeImage()!
let output = CGImageDestinationCreateWithURL(destination as CFURL,UTType.png.identifier as CFString,1,nil)!
CGImageDestinationAddImage(output,img,nil)
guard CGImageDestinationFinalize(output) else { fatalError("Could not write icon") }
