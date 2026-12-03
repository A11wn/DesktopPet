import Foundation
import CoreGraphics
import ImageIO
let folder=URL(fileURLWithPath:"/Users/allwn/Desktop/DesktopPet/verification/T11/video_batch/decoded_frames")
let files=try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil).filter{$0.pathExtension=="png" && $0.lastPathComponent.hasPrefix("S")}.sorted{$0.lastPathComponent<$1.lastPathComponent}
var records:[[String:Any]]=[]
for u in files {
 let src=CGImageSourceCreateWithURL(u as CFURL,nil)!,im=CGImageSourceCreateImageAtIndex(src,0,nil)!,w=im.width,h=im.height
 var a=[UInt8](repeating:0,count:w*h*4);var alpha:[Int]=[]
 a.withUnsafeMutableBytes{b in
  let c=CGContext(data:b.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGBitmapInfo.byteOrder32Big.rawValue|CGImageAlphaInfo.premultipliedLast.rawValue)!
  c.draw(im,in:CGRect(x:0,y:0,width:w,height:h));let p=b.bindMemory(to:UInt8.self)
  let pts:[(Int,Int)]=[(0,0),(w-1,0),(0,h-1),(w-1,h-1),(20,20),(w-21,20),(20,h-21),(w-21,h-21)]
  for(x,y) in pts{alpha.append(Int(p[(y*w+x)*4+3]))}
 }
 records.append(["file":u.lastPathComponent,"alpha":alpha])
 if alpha.max()!>0{print(u.lastPathComponent,alpha)}
}
let out=URL(fileURLWithPath:"/Users/allwn/Desktop/DesktopPet/verification/T11/video_batch/diagnostic_corner_alpha.json")
try JSONSerialization.data(withJSONObject:["scope":"Eight corner samples in decoded diagnostic PNGs only; not a full-frame background proof.","files":records],options:[.prettyPrinted,.sortedKeys]).write(to:out)
print("checked PNGs",files.count)
