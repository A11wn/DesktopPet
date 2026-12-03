import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
let root=URL(fileURLWithPath:"/Users/allwn/Desktop/DesktopPet")
let work=root.appendingPathComponent("verification/T11/video_batch")
let input=work.appendingPathComponent("decoded_frames")
let output=work.appendingPathComponent("evidence")
try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
let manifest=try JSONSerialization.jsonObject(with:Data(contentsOf:root.appendingPathComponent("animations(T10-video)/manifest.json"))) as! [String:Any]
let shots=manifest["shots"] as! [[String:Any]]
func load(_ url:URL)throws->CGImage {guard let s=CGImageSourceCreateWithURL(url as CFURL,nil),let im=CGImageSourceCreateImageAtIndex(s,0,nil) else{throw NSError(domain:"ContactSheets",code:1,userInfo:[NSLocalizedDescriptionKey:url.path])};return im}
func bbox(_ image:CGImage)->CGRect {
 let w=image.width,h=image.height;var bytes=[UInt8](repeating:0,count:w*h*4)
 return bytes.withUnsafeMutableBytes{ b in
  let c=CGContext(data:b.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGBitmapInfo.byteOrder32Big.rawValue|CGImageAlphaInfo.premultipliedLast.rawValue)!
  c.draw(image,in:CGRect(x:0,y:0,width:w,height:h));let p=b.bindMemory(to:UInt8.self);var x0=w,y0=h,x1=0,y1=0
  for y in 0..<h {for x in 0..<w {if p[(y*w+x)*4+3]>25{x0=min(x0,x);y0=min(y0,y);x1=max(x1,x+1);y1=max(y1,y+1)}}}
  return x1>x0 ? CGRect(x:x0,y:y0,width:x1-x0,height:y1-y0):CGRect.null
 }
}
func save(_ im:CGImage,_ url:URL)throws{let d=CGImageDestinationCreateWithURL(url as CFURL,UTType.png.identifier as CFString,1,nil)!;CGImageDestinationAddImage(d,im,nil);if !CGImageDestinationFinalize(d){throw NSError(domain:"ContactSheets",code:2)}}
func color(_ r:CGFloat,_ g:CGFloat,_ b:CGFloat)->NSColor{NSColor(calibratedRed:r,green:g,blue:b,alpha:1)}
for batch in 0..<4 {
 let available=shots.filter{guard let s=$0["shot"] as? String,let n=Int(s.dropFirst()) else{return false};return n>=batch*7+1 && n<=batch*7+7}
 if available.count != 7{continue}
 try autoreleasepool {
  let W=1800,H=1800,c=CGContext(data:nil,width:1800,height:1800,bitsPerComponent:8,bytesPerRow:7200,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
  c.setFillColor(color(0.06,0.08,0.12).cgColor);c.fill(CGRect(x:0,y:0,width:W,height:H))
  NSGraphicsContext.saveGraphicsState();defer{NSGraphicsContext.restoreGraphicsState()};NSGraphicsContext.current=NSGraphicsContext(cgContext:c,flipped:false)
  func text(_ s:String,_ x:CGFloat,_ top:CGFloat,_ w:CGFloat,_ size:CGFloat,_ bold:Bool=false){let style=NSMutableParagraphStyle();style.lineBreakMode = .byTruncatingTail;(s as NSString).draw(in:CGRect(x:x,y:CGFloat(H)-top-size-9,width:w,height:size+9),withAttributes:[.font:bold ? NSFont.boldSystemFont(ofSize:size):NSFont.systemFont(ofSize:size),.foregroundColor:NSColor.white,.paragraphStyle:style])}
  text("T11 · 最新补帧版透明 MOV / 解码回验",24,17,1750,27,true)
  text("每镜首 / 中 / 末帧；左浅底、右深底。按三帧联合轮廓统一裁框展示，非最终桌面尺寸。",24,58,1750,17)
  for (row,s) in available.enumerated(){
   let id=s["shot"] as! String,count=s["frame_count"] as! Int,indices=[0,count/2,count-1]
   let imgs=try indices.map{try load(input.appendingPathComponent(String(format:"%@_%04d.png",id,$0)))}
   var crop=imgs.map(bbox).reduce(CGRect.null){$0.union($1)};let full=CGRect(x:0,y:0,width:imgs[0].width,height:imgs[0].height)
   crop=crop.isNull ? full:crop.insetBy(dx:-10,dy:-10).intersection(full)
   let top=CGFloat(103+row*239)
   text("\(id)  \(s["stage"] as? String ?? "") · \(s["name"] as? String ?? "")  / \(count)帧",24,top,1750,18,true)
   for col in 0..<6{
    let rect=CGRect(x:24+col*294,y:H-Int(top)-215,width:282,height:179)
    c.setFillColor((col<3 ? color(0.94,0.94,0.92):color(0.10,0.13,0.18)).cgColor);c.fill(rect)
    let im=imgs[col%3].cropping(to:crop)!,scale=min((rect.width-12)/CGFloat(im.width),(rect.height-8)/CGFloat(im.height)),w=CGFloat(im.width)*scale,h=CGFloat(im.height)*scale
    c.interpolationQuality = .high;c.draw(im,in:CGRect(x:rect.midX-w/2,y:rect.midY-h/2,width:w,height:h))
    text("\(["首帧","中帧","末帧"][col%3]) #\(indices[col%3])",rect.minX+5,top+217,270,12)
   }
  }
  try save(c.makeImage()!,output.appendingPathComponent(String(format:"contact_%02d_%02d.png",batch*7+1,batch*7+7)))
 }
}
print("Rendered available full groups")
