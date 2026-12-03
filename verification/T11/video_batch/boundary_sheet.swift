import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
let root=URL(fileURLWithPath:"/Users/allwn/Desktop/DesktopPet/verification/T11/video_batch")
let input=root.appendingPathComponent("decoded_frames"),output=root.appendingPathComponent("evidence/boundary_source_comparison.png")
let cases:[(String,Int,String)]=[("S14",60,"悬空耳尖 / 2.50秒"),("S16",0,"喝水片头尾巴 / 0.00秒"),("S17",326,"出窝时竖尾 / 13.58秒"),("S19",110,"翻滚后尾巴 / 4.58秒"),("S26",0,"入窝片头尾巴 / 0.00秒"),("S26",270,"出窝伸展时竖尾 / 11.25秒")]
func load(_ url:URL)throws->CGImage{guard let s=CGImageSourceCreateWithURL(url as CFURL,nil),let im=CGImageSourceCreateImageAtIndex(s,0,nil)else{throw NSError(domain:"BoundarySheet",code:1,userInfo:[NSLocalizedDescriptionKey:url.path])};return im}
let W=1440,H=2220,c=CGContext(data:nil,width:1440,height:2220,bitsPerComponent:8,bytesPerRow:5760,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
c.setFillColor(NSColor(calibratedRed:0.07,green:0.09,blue:0.13,alpha:1).cgColor);c.fill(CGRect(x:0,y:0,width:W,height:H))
NSGraphicsContext.saveGraphicsState();defer{NSGraphicsContext.restoreGraphicsState()};NSGraphicsContext.current=NSGraphicsContext(cgContext:c,flipped:false)
func label(_ text:String,_ x:CGFloat,_ top:CGFloat,_ w:CGFloat,_ sz:CGFloat,_ bold:Bool=false){(text as NSString).draw(in:CGRect(x:x,y:CGFloat(H)-top-sz-8,width:w,height:sz+8),withAttributes:[.font:bold ? NSFont.boldSystemFont(ofSize:sz):NSFont.systemFont(ofSize:sz),.foregroundColor:NSColor.white])}
label("T11 · 画面边界对照：原片 / 透明 MOV",24,18,1390,28,true)
label("完整源画布等比显示；红框是视频原始边界，不是重新裁图。零基帧号。",24,62,1390,18)
for(row,item) in cases.enumerated(){
 let(id,frame,caption)=item,top=CGFloat(110+row*345)
 label("\(id) #\(frame) · \(caption)",24,top,1380,19,true)
 for col in 0..<2{
  let prefix=col==0 ? "raw_":"",im=try load(input.appendingPathComponent(String(format:"%@%@_%04d.png",prefix,id,frame)))
  let cell=CGRect(x:24+col*710,y:H-Int(top)-309,width:686,height:274)
  c.setFillColor(NSColor(calibratedWhite:0.95,alpha:1).cgColor);c.fill(cell)
  let scale=min((cell.width-8)/CGFloat(im.width),(cell.height-8)/CGFloat(im.height)),w=CGFloat(im.width)*scale,h=CGFloat(im.height)*scale
  let rect=CGRect(x:cell.midX-w/2,y:cell.midY-h/2,width:w,height:h)
  c.interpolationQuality = .high;c.draw(im,in:rect);c.setStrokeColor(NSColor.systemRed.cgColor);c.setLineWidth(1.5);c.stroke(rect)
  label(col==0 ? "原片：未抠图":"透明 MOV：实际解码",cell.minX,top+311,686,15)
 }
}
let d=CGImageDestinationCreateWithURL(output as CFURL,UTType.png.identifier as CFString,1,nil)!;CGImageDestinationAddImage(d,c.makeImage()!,nil);guard CGImageDestinationFinalize(d)else{fatalError("save failed")}
print(output.path)
