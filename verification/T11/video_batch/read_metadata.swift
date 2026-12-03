import Foundation
import AVFoundation
let root=URL(fileURLWithPath:"/Users/allwn/Desktop/DesktopPet")
let inventory=root.appendingPathComponent("verification/T11/video_batch/inventory.json")
var obj=try JSONSerialization.jsonObject(with:Data(contentsOf:inventory)) as! [String:Any]
var rows=obj["shots"] as! [[String:Any]]
func meta(_ relative:String)->[String:Any] {
 let asset=AVURLAsset(url:root.appendingPathComponent(relative))
 guard let t=asset.tracks(withMediaType:.video).first else{return ["error":"no video"]}
 var codec=""
 if let f=t.formatDescriptions.first {let n=CMFormatDescriptionGetMediaSubType(f as! CMFormatDescription);codec=String(bytes:[UInt8((n>>24)&255),UInt8((n>>16)&255),UInt8((n>>8)&255),UInt8(n&255)],encoding:.ascii) ?? "?"}
 return ["source_size":[Int(t.naturalSize.width),Int(t.naturalSize.height)],"nominal_fps":Double(t.nominalFrameRate),"video_duration_s":CMTimeGetSeconds(t.timeRange.duration),"container_duration_s":CMTimeGetSeconds(asset.duration),"has_alpha":t.hasMediaCharacteristic(.containsAlphaChannel),"codec":codec,"audio_tracks":asset.tracks(withMediaType:.audio).count,"transform":[t.preferredTransform.a,t.preferredTransform.b,t.preferredTransform.c,t.preferredTransform.d,t.preferredTransform.tx,t.preferredTransform.ty]]
}
for i in rows.indices {rows[i]["original_metadata"]=meta(rows[i]["original_file"] as! String);rows[i]["green_metadata"]=meta(rows[i]["green_file"] as! String)}
obj["shots"]=rows
try JSONSerialization.data(withJSONObject:obj,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]).write(to:inventory,options:.atomic)
for r in rows{print(r["shot"]!,r["original_metadata"]!,r["green_metadata"]!)}
