import Foundation
import AppKit
import AVFoundation
import CoreVideo
import VideoToolbox
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import CryptoKit

// Standalone T10/T11 media utility, not the DesktopPet client.
// Inputs remain unchanged. Native GUI launch grants normal AV media-service access.
let root = URL(fileURLWithPath: "/Users/allwn/Desktop/DesktopPet")
let work = root.appendingPathComponent("verification/T11/video_batch")
let outputFolder = root.appendingPathComponent("animations(T10-video)")
let inputFolder = root.appendingPathComponent("animations(T10)/美图秀秀抠像视频")
let fm = FileManager.default
func failure(_ message:String)->NSError { NSError(domain:"DesktopPet.TransparentVideo",code:1,userInfo:[NSLocalizedDescriptionKey:message]) }
func sha(_ url:URL)throws->String { SHA256.hash(data:try Data(contentsOf:url)).map{String(format:"%02x",$0)}.joined() }
func writeJSON(_ value:Any,_ url:URL)throws {try JSONSerialization.data(withJSONObject:value,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]).write(to:url,options:.atomic)}
func rel(_ url:URL)->String {url.path.replacingOccurrences(of:root.path+"/",with:"")}

func greenPlate(_ bytes:UnsafeMutablePointer<UInt8>,_ stride:Int,_ width:Int,_ height:Int)throws->(Double,Double,Double) {
    var blue=[Int](repeating:0,count:256),green=blue,red=blue,total=0
    // The repaired exports may use a darker green after range conversion.
    // Estimate its modal RGB using only strongly green, low-red/blue pixels.
    for y in Swift.stride(from:0,to:height,by:8){for x in Swift.stride(from:0,to:width,by:8){
        let i=y*stride+x*4,b=Int(bytes[i]),g=Int(bytes[i+1]),r=Int(bytes[i+2])
        if r<60 && b<60 && g>100 && g-max(r,b)>90 {blue[b] += 1;green[g] += 1;red[r] += 1;total += 1}
    }}
    guard total>64 else{throw failure("Not enough confident green background for chroma calibration")}
    func mode(_ histogram:[Int])->Double {Double(histogram.indices.max{histogram[$0]<histogram[$1]}!)/255}
    return (mode(blue),mode(green),mode(red))
}

struct VideoInput {
    let asset:AVURLAsset, track:AVAssetTrack, reader:AVAssetReader, frames:AVAssetReaderTrackOutput
    let width:Int, height:Int, fps:Double, duration:Double
    init(_ url:URL)throws {
        asset=AVURLAsset(url:url)
        guard let t=asset.tracks(withMediaType:.video).first else{throw failure("Missing video track: \(url.path)")}
        track=t; width=Int(t.naturalSize.width);height=Int(t.naturalSize.height);fps=Double(t.nominalFrameRate);duration=CMTimeGetSeconds(t.timeRange.end)
        reader=try AVAssetReader(asset:asset)
        frames=AVAssetReaderTrackOutput(track:t,outputSettings:[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA])
        frames.alwaysCopiesSampleData=false
        guard reader.canAdd(frames) else{throw failure("Reader output unsupported")};reader.add(frames)
    }
    func start()throws {guard reader.startReading() else{throw reader.error ?? failure("Reader start failed")}}
}

func savePNG(_ buffer:CVPixelBuffer,_ url:URL)throws {
    CVPixelBufferLockBaseAddress(buffer,.readOnly);defer{CVPixelBufferUnlockBaseAddress(buffer,.readOnly)}
    let w=CVPixelBufferGetWidth(buffer),h=CVPixelBufferGetHeight(buffer),stride=CVPixelBufferGetBytesPerRow(buffer)
    let data=Data(bytes:CVPixelBufferGetBaseAddress(buffer)!,count:stride*h)
    let provider=CGDataProvider(data:data as CFData)!
    let info=CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedFirst.rawValue).union(.byteOrder32Little)
    guard let image=CGImage(width:w,height:h,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:stride,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:info,provider:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent),let destination=CGImageDestinationCreateWithURL(url as CFURL,UTType.png.identifier as CFString,1,nil) else{throw failure("Cannot prepare diagnostic PNG")}
    CGImageDestinationAddImage(destination,image,nil)
    guard CGImageDestinationFinalize(destination) else{throw failure("Cannot write diagnostic PNG")}
}

func auditCorners(_ url:URL)throws->(Int,Int) {
    let video=try VideoInput(url);try video.start()
    var frames=0,maximum=0
    while let sample=video.frames.copyNextSampleBuffer(){
        guard let pb=CMSampleBufferGetImageBuffer(sample) else{throw failure("Cached output frame missing")}
        CVPixelBufferLockBaseAddress(pb,.readOnly)
        let p=CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to:UInt8.self),stride=CVPixelBufferGetBytesPerRow(pb)
        let w=CVPixelBufferGetWidth(pb),h=CVPixelBufferGetHeight(pb)
        for i in [3,(w-1)*4+3,(h-1)*stride+3,(h-1)*stride+(w-1)*4+3]{maximum=max(maximum,Int(p[i]))}
        CVPixelBufferUnlockBaseAddress(pb,.readOnly);frames += 1
    }
    guard video.reader.status == .completed else{throw video.reader.error ?? failure("Cached corner audit decode incomplete")}
    return (frames,maximum)
}

func captureFrames(_ url:URL,_ indices:Set<Int>,_ prefix:String)throws {
    let video=try VideoInput(url);try video.start();var i=0
    let last=indices.max() ?? -1
    while let sample=video.frames.copyNextSampleBuffer(){
        try autoreleasepool {
            if indices.contains(i),let pb=CMSampleBufferGetImageBuffer(sample){try savePNG(pb,work.appendingPathComponent(String(format:"decoded_frames/%@_%04d.png",prefix,i)))}
        }
        if i>=last{video.reader.cancelReading();return};i += 1
    }
    throw video.reader.error ?? failure("Diagnostic source ended before selected frame")
}

func convert(_ ref:[String:Any],progress:(String)->Void)throws->[String:Any] {
    let began=Date(),id=ref["shot"] as! String
    let basename=URL(fileURLWithPath:ref["source"] as! String).deletingPathExtension().lastPathComponent
    let source=inputFolder.appendingPathComponent(basename+"_美图设计室.mp4")
    let inputHash=try sha(source)
    let input=try VideoInput(source),w=input.width,h=input.height
    let staged=outputFolder.appendingPathComponent(id+".encoding.mov"),final=outputFolder.appendingPathComponent(id+".mov")
    if fm.fileExists(atPath:staged.path){try fm.removeItem(at:staged)}
    let writer=try AVAssetWriter(outputURL:staged,fileType:.mov)
    let compression:[String:Any]=[AVVideoAverageBitRateKey:8_000_000,AVVideoMaxKeyFrameIntervalKey:24,kVTCompressionPropertyKey_TargetQualityForAlpha as String:1.0,kVTCompressionPropertyKey_AlphaChannelMode as String:kVTAlphaChannelMode_PremultipliedAlpha]
    let writeInput=AVAssetWriterInput(mediaType:.video,outputSettings:[AVVideoCodecKey:AVVideoCodecType.hevcWithAlpha,AVVideoWidthKey:w,AVVideoHeightKey:h,AVVideoCompressionPropertiesKey:compression])
    writeInput.expectsMediaDataInRealTime=false;writeInput.transform=input.track.preferredTransform
    let attributes:[String:Any]=[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,kCVPixelBufferWidthKey as String:w,kCVPixelBufferHeightKey as String:h,kCVPixelBufferIOSurfacePropertiesKey as String:[:]]
    let adaptor=AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:writeInput,sourcePixelBufferAttributes:attributes)
    guard writer.canAdd(writeInput) else{throw failure("HEVC alpha writer unsupported")};writer.add(writeInput)
    guard writer.startWriting() else{throw writer.error ?? failure("Writer start failed")}
    writer.startSession(atSourceTime:.zero);try input.start()
    var timestamps:[Double]=[]
    var firstPlate:[Double]=[],plateGreenMin=1.0,plateGreenMax=0.0
    while let sample=input.frames.copyNextSampleBuffer() {
        try autoreleasepool {
            guard let src=CMSampleBufferGetImageBuffer(sample) else{throw failure("Source image missing")}
            while !writeInput.isReadyForMoreMediaData {
                guard writer.status == .writing else{throw writer.error ?? failure("Writer stopped")};Thread.sleep(forTimeInterval:0.002)
            }
            var target:CVPixelBuffer?
            guard let pool=adaptor.pixelBufferPool,CVPixelBufferPoolCreatePixelBuffer(nil,pool,&target)==kCVReturnSuccess,let dst=target else{throw failure("Destination buffer unavailable")}
            CVPixelBufferLockBaseAddress(src,.readOnly);CVPixelBufferLockBaseAddress(dst,[])
            let p=CVPixelBufferGetBaseAddress(src)!.assumingMemoryBound(to:UInt8.self),q=CVPixelBufferGetBaseAddress(dst)!.assumingMemoryBound(to:UInt8.self)
            let ps=CVPixelBufferGetBytesPerRow(src),qs=CVPixelBufferGetBytesPerRow(dst)
            let (plateB,plateG,plateR)=try greenPlate(p,ps,w,h)
            let plateExcess=max(0.1,plateG-max(plateR,plateB))
            if firstPlate.isEmpty{firstPlate=[plateR*255,plateG*255,plateB*255]}
            plateGreenMin=min(plateGreenMin,plateG);plateGreenMax=max(plateGreenMax,plateG)
            for y in 0..<h {for x in 0..<w {
                let i=y*ps+x*4,j=y*qs+x*4
                let b=Double(p[i])/255,g=Double(p[i+1])/255,r=Double(p[i+2])/255,m=max(r,b),excess=max(0,g-m)
                // The green composite R/B already contain premultiplied foreground.
                // Multiplying them by recovered alpha again would darken fur edges.
                let normalizedExcess=excess/plateExcess
                var a=max(0,min(1,1-normalizedExcess));if normalizedExcess>0.90{a=max(0,(a-0.02)/0.08)*0.10}
                let correctedB=max(0,b-(1-a)*plateB),correctedR=max(0,r-(1-a)*plateR)
                let greenWithoutPlate=max(0,g-(1-a)*plateG)
                let correctedG=excess>0.01 ? min(greenWithoutPlate,max(correctedR,correctedB)):greenWithoutPlate
                let ai=(a*255).rounded()
                q[j]=UInt8(max(0,min(ai,correctedB*255)).rounded());q[j+1]=UInt8(max(0,min(ai,correctedG*255)).rounded());q[j+2]=UInt8(max(0,min(ai,correctedR*255)).rounded());q[j+3]=UInt8(ai)
            }}
            CVPixelBufferUnlockBaseAddress(dst,[]);CVPixelBufferUnlockBaseAddress(src,.readOnly)
            CVBufferSetAttachment(dst,kCVImageBufferAlphaChannelModeKey,kCVImageBufferAlphaChannelMode_PremultipliedAlpha,.shouldPropagate)
            let pts=CMSampleBufferGetPresentationTimeStamp(sample)
            guard adaptor.append(dst,withPresentationTime:pts) else{throw writer.error ?? failure("Frame append failed")}
            timestamps.append(CMTimeGetSeconds(pts))
            if timestamps.count%96==0{progress("\(id) · 已编码 \(timestamps.count) 帧")}
        }
    }
    guard input.reader.status == .completed,!timestamps.isEmpty else{throw input.reader.error ?? failure("Source decode incomplete")}
    writeInput.markAsFinished();writer.endSession(atSourceTime:input.track.timeRange.end)
    let semaphore=DispatchSemaphore(value:0);writer.finishWriting{semaphore.signal()};semaphore.wait()
    guard writer.status == .completed else{throw writer.error ?? failure("Encoding failed")}
    progress("\(id) · 回读全部 \(timestamps.count) 帧，核验透明通道…")
    let verify=try VideoInput(staged);try verify.start()
    var count=0,alphaMin=255,alphaMax=0,semiFrames=0,transparentFrames=0,emptyFrames=0,maximumPTSError=0.0
    var cornerAlphaMaximum=0
    var alphaModes=Set<String>(),metrics:[[String:Any]]=[]
    let extras:[String:Set<Int>]=["S06":[20],"S07":[0],"S09":[235],"S17":[326],"S26":[10],"S27":[10],"S28":[40]]
    var selected=Set([0,timestamps.count/4,timestamps.count/2,timestamps.count*3/4,timestamps.count-1]);selected.formUnion(extras[id] ?? [])
    var savedFrames:[Int]=[]
    while let sample=verify.frames.copyNextSampleBuffer() {
        try autoreleasepool {
            guard let pb=CMSampleBufferGetImageBuffer(sample) else{throw failure("Decoded output frame missing")}
            if let mode=CVBufferCopyAttachment(pb,kCVImageBufferAlphaChannelModeKey,nil){alphaModes.insert(String(describing:mode))}
            CVPixelBufferLockBaseAddress(pb,.readOnly)
            let p=CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to:UInt8.self),stride=CVPixelBufferGetBytesPerRow(pb)
            for position in [3,(w-1)*4+3,(h-1)*stride+3,(h-1)*stride+(w-1)*4+3]{cornerAlphaMaximum=max(cornerAlphaMaximum,Int(p[position]))}
            var semi=false,transparent=false,area=0,x0=w,y0=h,x1=0,y1=0
            for y in 0..<h {for x in 0..<w {
                let a=Int(p[y*stride+x*4+3]);alphaMin=min(alphaMin,a);alphaMax=max(alphaMax,a)
                if a==0{transparent=true};if a>0 && a<255{semi=true}
                if a>32{area += 1;x0=min(x0,x);y0=min(y0,y);x1=max(x1,x+1);y1=max(y1,y+1)}
            }}
            CVPixelBufferUnlockBaseAddress(pb,.readOnly)
            if semi{semiFrames += 1};if transparent{transparentFrames += 1};if area==0{emptyFrames += 1}
            let pts=CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample))
            guard count<timestamps.count else{throw failure("Output contains extra frames")}
            maximumPTSError=max(maximumPTSError,abs(pts-timestamps[count]))
            metrics.append(["frame":count,"pts_s":pts,"alpha_gt32_pixels":area,"bbox_xyxy":area>0 ? [x0,y0,x1,y1]:[0,0,0,0]])
            if selected.contains(count){try savePNG(pb,work.appendingPathComponent(String(format:"decoded_frames/%@_%04d.png",id,count)));savedFrames.append(count)}
            count += 1
        }
    }
    guard verify.reader.status == .completed,count==timestamps.count,maximumPTSError<0.001,verify.track.hasMediaCharacteristic(.containsAlphaChannel),alphaMin==0,alphaMax==255,emptyFrames==0,transparentFrames==count,cornerAlphaMaximum==0 else{throw verify.reader.error ?? failure("Output verification failed: count=\(count)/\(timestamps.count), alpha=\(alphaMin)...\(alphaMax), empty=\(emptyFrames), PTS=\(maximumPTSError), clearFrames=\(transparentFrames), cornerAlpha=\(cornerAlphaMaximum)")}
    guard try sha(source)==inputHash else{throw failure("Source changed during conversion; rerun this shot")}
    if fm.fileExists(atPath:final.path){try fm.removeItem(at:final)};try fm.moveItem(at:staged,to:final)
    let sourceAttributes=try fm.attributesOfItem(atPath:source.path),outputAttributes=try fm.attributesOfItem(atPath:final.path)
    var record:[String:Any]=[:]
    record["shot"]=id;record["name"]=ref["name"] ?? "";record["stage"]=ref["stage"] ?? ""
    record["file"]=final.lastPathComponent;record["input_file"]=rel(source)
    record["input_sha256"]=inputHash;record["output_sha256"]=try sha(final)
    record["source_size"]=[w,h];record["source_fps"]=input.fps
    record["source_duration_s"]=input.duration;record["output_duration_s"]=verify.duration
    record["frame_count"]=count;record["decoded_frame_count"]=count;record["contains_alpha"]=true
    record["alpha_min"]=alphaMin;record["alpha_max"]=alphaMax
    record["frames_with_semitransparency"]=semiFrames;record["frames_with_transparency"]=transparentFrames
    record["empty_frames"]=emptyFrames;record["max_pts_difference_s"]=maximumPTSError
    record["maximum_corner_alpha_all_frames"]=cornerAlphaMaximum
    record["every_frame_corner_alpha_max"]=cornerAlphaMaximum
    record["corner_alpha_audited_frames"]=count
    record["decoded_alpha_modes"]=Array(alphaModes)
    record["input_bytes"]=sourceAttributes[.size] as? UInt64 ?? 0
    record["output_bytes"]=outputAttributes[.size] as? UInt64 ?? 0
    record["geometry_verified"]=false
    record["geometry_status"]="reference-only; new or revised video geometry requires review"
    record["reference_geometry"]=ref;record["diagnostic_frames"]=savedFrames
    record["processing_seconds"]=Date().timeIntervalSince(began)
    record["verified_at"]=ISO8601DateFormatter().string(from:Date());record["audio_copied"]=false
    record["key_revision"]="per-frame-modal-green-v2"
    record["first_frame_green_plate_rgb_0_255"]=firstPlate
    record["green_plate_G_range_0_255"]=[plateGreenMin*255,plateGreenMax*255]
    let rawURL=root.appendingPathComponent(ref["source"] as! String)
    if fm.fileExists(atPath:rawURL.path){record["current_original_sha256"]=try sha(rawURL);record["original_matches_old_manifest"]=(record["current_original_sha256"] as? String)==(ref["source_sha256"] as? String)}
    try writeJSON(["shot":id,"input_sha256":inputHash,"output_sha256":record["output_sha256"]!,"frames":metrics],work.appendingPathComponent("metrics/\(id).json"))
    return record
}

func batch(progress:@escaping(String)->Void)throws {
    for folder in [work,outputFolder,work.appendingPathComponent("decoded_frames"),work.appendingPathComponent("metrics")]{try fm.createDirectory(at:folder,withIntermediateDirectories:true)}
    let sourceManifest=try JSONSerialization.jsonObject(with:Data(contentsOf:root.appendingPathComponent("animations(T10)/manifest.json"))) as! [String:Any]
    let refs=sourceManifest["shots"] as! [[String:Any]]
    var cached:[String:[String:Any]]=[:]
    if let existing=(try? JSONSerialization.jsonObject(with:Data(contentsOf:outputFolder.appendingPathComponent("manifest.json")))) as? [String:Any],let shots=existing["shots"] as? [[String:Any]] {
        for shot in shots{if let id=shot["shot"] as? String{cached[id]=shot}}
    }
    var records:[[String:Any]]=[],errors:[[String:String]]=[]
    let began=Date()
    func save(_ complete:Bool)throws {
        var result:[String:Any]=[:]
        result["schema_version"]=1;result["asset_version"]="T10-video-meitu-2026-12-03"
        result["conversion_complete"]=complete;result["required_shots"]=refs.count;result["completed_shots"]=records.count
        result["failures"]=errors;result["shots"]=records;result["codec"]="HEVC with Alpha"
        result["alpha_mode"]="premultiplied";result["source_assets_modified"]=false;result["audio_copied"]=false
        result["geometry_and_loop_acceptance"]="pending separate visual review"
        result["started_at"]=ISO8601DateFormatter().string(from:began)
        result["updated_at"]=ISO8601DateFormatter().string(from:Date())
        result["processing_seconds"]=Date().timeIntervalSince(began)
        result["method"]="Green-dominance soft alpha with green-background contribution subtraction. Per-frame green-plate RGB calibration for repaired exports with altered color range. Earlier fully verified standard-green results can be reused only when input and output hashes still match. R/B are not multiplied by alpha twice. Original presentation timestamps and video duration preserved. No frame insertion, deletion, freezing or generative repair."
        try writeJSON(result,outputFolder.appendingPathComponent("manifest.json"));try writeJSON(result,work.appendingPathComponent("conversion_manifest.json"))
    }
    try save(false)
    for (i,ref) in refs.enumerated(){
        let id=ref["shot"] as! String;progress("\(i+1)/\(refs.count) · \(id) · \(ref["name"] as? String ?? "")")
        do{
            let basename=URL(fileURLWithPath:ref["source"] as! String).deletingPathExtension().lastPathComponent
            let source=inputFolder.appendingPathComponent(basename+"_美图设计室.mp4"),final=outputFolder.appendingPathComponent(id+".mov")
            if var prior=cached[id],prior["input_sha256"] as? String == (try sha(source)),fm.fileExists(atPath:final.path),prior["output_sha256"] as? String == (try sha(final)) {
                progress("\(id) · 全帧检查既有透明视频的四角背景…")
                let (auditedCount,cornerMax)=try auditCorners(final)
                if cornerMax==0,auditedCount==prior["frame_count"] as? Int,prior["frames_with_transparency"] as? Int==auditedCount {
                    if prior["key_revision"]==nil{prior["key_revision"]="standard-green-v1"}
                    prior["every_frame_corner_alpha_max"]=cornerMax;prior["maximum_corner_alpha_all_frames"]=cornerMax
                    prior["corner_alpha_audited_frames"]=auditedCount
                    records.append(prior);progress("\(id) · 哈希一致，全部 \(auditedCount) 帧四角背景完全透明")
                }else{
                    progress("\(id) · 检出背景残留，正在按实际绿底重转…")
                    records.append(try convert(ref,progress:progress))
                }
            }else{records.append(try convert(ref,progress:progress))}
        }catch{errors.append(["shot":id,"error":String(describing:error)]);progress("\(id) 失败：\(error.localizedDescription)")}
        try save(false)
    }
    try save(records.count==refs.count && errors.isEmpty)
    progress("导出原片裁切位置对照证据…")
    let rawSamples:[String:Set<Int>]=["S14":[60],"S16":[0],"S19":[110],"S17":[326],"S26":[0,270]]
    do {
        for ref in refs {
            let id=ref["shot"] as! String
            if let indices=rawSamples[id]{try captureFrames(root.appendingPathComponent(ref["source"] as! String),indices,"raw_"+id)}
        }
        try captureFrames(outputFolder.appendingPathComponent("S19.mov"),[110],"S19")
    } catch {try? String(describing:error).write(to:work.appendingPathComponent("evidence_extraction_error.txt"),atomically:true,encoding:.utf8)}
    progress("处理结束：成功 \(records.count)/\(refs.count)，失败 \(errors.count)。\n每条已完整回读验证，视觉验收另行进行。")
}

final class ConverterDelegate:NSObject,NSApplicationDelegate {
    var window:NSWindow?
    var status:NSTextField?
    func applicationDidFinishLaunching(_ notification:Notification) {
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:620,height:190),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        window.title="雪糕 · 最新 28 镜透明视频转换 v2"
        let status=NSTextField(wrappingLabelWithString:"正在校准绿底并核验透明视频…")
        status.frame=NSRect(x:24,y:28,width:572,height:125);status.font = .systemFont(ofSize:17)
        window.contentView!.addSubview(status);self.window=window;self.status=status
        let menu=NSMenu(),appItem=NSMenuItem(),appMenu=NSMenu()
        let quit=NSMenuItem(title:"退出透明视频转换",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        quit.target=NSApplication.shared;appMenu.addItem(quit);appItem.submenu=appMenu;menu.addItem(appItem)
        NSApplication.shared.mainMenu=menu
        window.center();window.makeKeyAndOrderFront(nil)
        try? "applicationDidFinishLaunching\n".write(to:work.appendingPathComponent("converter_startup.txt"),atomically:true,encoding:.utf8)
        DispatchQueue.global(qos:.userInitiated).async {
            do{try batch{message in DispatchQueue.main.async{status.stringValue=message}}}
            catch{let message="转换停止：\(error.localizedDescription)";try? message.write(to:work.appendingPathComponent("conversion_error.txt"),atomically:true,encoding:.utf8);DispatchQueue.main.async{status.stringValue=message}}
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool {true}
}
let app=NSApplication.shared
let delegate=ConverterDelegate()
app.setActivationPolicy(.regular);app.delegate=delegate
app.run()
