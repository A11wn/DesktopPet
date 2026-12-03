// Independent transparent-video acceptance viewer; not the production desktop client.
import Foundation
import AppKit
import AVFoundation
import QuartzCore
import CryptoKit

let project = URL(fileURLWithPath: "/Users/allwn/Desktop/DesktopPet")
let work = project.appendingPathComponent("verification/T11/video_batch")
let movies = project.appendingPathComponent("animations(T10-video)")
func readJSON(_ path: URL) -> [String:Any] { (try? JSONSerialization.jsonObject(with:Data(contentsOf:path))) as? [String:Any] ?? [:] }
func pair(_ value:Any?) -> [Double]? {
    guard let numbers=value as? [NSNumber],numbers.count==2 else{return nil};return numbers.map{$0.doubleValue}
}
func sha(_ path:URL)->String {guard let d=try? Data(contentsOf:path) else{return ""};return SHA256.hash(data:d).map{String(format:"%02x",$0)}.joined()}
func writeJSON(_ value:[String:Any],_ path:URL) {if let data=try? JSONSerialization.data(withJSONObject:value,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]){try? data.write(to:path,options:.atomic)}}

final class VideoSurface:NSView {
    let video=AVPlayerLayer()
    var canvas=CGSize(width:300,height:225)
    var foot=CGPoint(x:150,y:190)
    var zoom:CGFloat=1
    var fill=NSColor.clear {didSet{layer?.backgroundColor=fill.cgColor}}
    override init(frame:NSRect){
        super.init(frame:frame)
        wantsLayer=true
        layer=CALayer()
        layer!.backgroundColor=fill.cgColor
        layer!.masksToBounds=true
        video.videoGravity = .resizeAspect
        layer!.addSublayer(video)
        positionVideo()
    }
    required init?(coder:NSCoder){fatalError("init(coder:)")}
    override func layout(){super.layout();positionVideo()}
    override func setFrameSize(_ newSize:NSSize){super.setFrameSize(newSize);positionVideo()}
    override func viewDidMoveToWindow(){super.viewDidMoveToWindow();positionVideo()}
    func positionVideo(){
        CATransaction.begin();CATransaction.setDisableActions(true)
        if video.superlayer !== layer {video.removeFromSuperlayer();layer?.addSublayer(video)}
        let anchor=CGPoint(x:bounds.midX,y:55)
        video.frame=CGRect(x:anchor.x-foot.x*zoom,y:anchor.y-(canvas.height-foot.y)*zoom,width:canvas.width*zoom,height:canvas.height*zoom)
        CATransaction.commit()
    }
    func diagnostics()->[String:Any]{["ready_for_display":video.isReadyForDisplay,"video_layer_attached":video.superlayer === layer,"window_visible":window?.isVisible ?? false,"layer_frame":[video.frame.origin.x,video.frame.origin.y,video.frame.width,video.frame.height]]}
}

final class Preview:NSObject,NSApplicationDelegate,NSWindowDelegate {
    var window:NSWindow!
    var desk:NSWindow!
    let left=VideoSurface(frame:NSRect(x:16,y:108,width:542,height:440))
    let right=VideoSurface(frame:NSRect(x:578,y:108,width:542,height:440))
    let desktop=VideoSurface(frame:NSRect(x:0,y:0,width:500,height:410))
    var players=[AVPlayer(),AVPlayer(),AVPlayer()]
    var popup=NSPopUpButton()
    var info=NSTextField(labelWithString:"")
    var status=NSTextField(wrappingLabelWithString:"")
    var pauseButton=NSButton()
    var refs:[[String:Any]]=[]
    var current=0
    var row:[String:Any]=[:]
    var url=URL(fileURLWithPath:"/")
    var started=Date()
    var duration:Double=0
    var size=CGSize.zero
    var containsAlpha=false
    var zoom:CGFloat=1
    var paused=false
    var firstReady:[Double?]=[nil,nil,nil]
    var readySeen=[false,false,false]
    var samples=0
    var completedPlays=0
    var progressSamples:[Double]=[]
    var currentErrors:[String]=[]
    var errors:[String]=[]
    var geometryStatus="unverified"
    var geometryNote=""
    var geometrySource=""
    var geometries:[String:Any]=[:]
    var auditing=false
    var triple=false
    var auditComplete=false
    var auditStarted=Date()
    var results:[[String:Any]]=[]
    var timer:Timer?
    var endObserver:NSObjectProtocol?
    var sourceHash=""
    var desktopVisible=true
    var desktopBackdrop=0
    var selectedID:String{current<refs.count ? (refs[current]["shot"] as? String ?? ""):""}

    func applicationDidFinishLaunching(_ notification:Notification){
        refs=readJSON(project.appendingPathComponent("animations(T10)/manifest.json"))["shots"] as? [[String:Any]] ?? []
        guard refs.count==28 else {NSApplication.shared.terminate(nil);return}
        setup()
        timer=Timer.scheduledTimer(withTimeInterval:0.2,repeats:true){[weak self]_ in self?.tick()}
        load(0)
        if CommandLine.arguments.contains("--audit"){startAudit()}
    }
    func setup(){
        let menu=NSMenu()
        let applicationMenu=NSMenu()
        applicationMenu.addItem(withTitle:"退出透明视频验收",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        let applicationItem=NSMenuItem();applicationItem.submenu=applicationMenu;menu.addItem(applicationItem);NSApplication.shared.mainMenu=menu
        window=NSWindow(contentRect:NSRect(x:0,y:0,width:1136,height:672),styleMask:[.titled,.closable,.miniaturizable],backing:.buffered,defer:false)
        window.title="雪糕 · 全套透明视频验收"
        window.delegate=self
        let content=window.contentView!
        popup=NSPopUpButton(frame:NSRect(x:16,y:618,width:380,height:30),pullsDown:false)
        for r in refs{popup.addItem(withTitle:"\(r["shot"] ?? "") · \(r["stage"] ?? "") · \(r["name"] ?? "")")}
        popup.target=self;popup.action=#selector(selectShot);content.addSubview(popup)
        var x:CGFloat=412
        func button(_ title:String,_ action:Selector,_ width:CGFloat)->NSButton{
            let b=NSButton(title:title,target:self,action:action);b.frame=NSRect(x:x,y:617,width:width,height:32);b.bezelStyle = .rounded;content.addSubview(b);x += width+6;return b
        }
        _=button("上一镜",#selector(previous),68)
        _=button("下一镜",#selector(next),68)
        pauseButton=button("暂停",#selector(togglePause),64)
        _=button("1× / 2×",#selector(toggleZoom),76)
        _=button("全套巡检",#selector(startAudit),84)
        _=button("当前3遍",#selector(startTriple),84)
        _=button("刷新",#selector(refresh),62)
        info.frame=NSRect(x:18,y:582,width:1100,height:24);info.font = .systemFont(ofSize:13);content.addSubview(info)
        left.fill=NSColor(calibratedWhite:0.95,alpha:1);right.fill=NSColor(calibratedRed:0.09,green:0.11,blue:0.15,alpha:1)
        content.addSubview(left);content.addSubview(right)
        func label(_ text:String,_ x:CGFloat){let l=NSTextField(labelWithString:text);l.frame=NSRect(x:x,y:555,width:520,height:20);l.font = .systemFont(ofSize:13,weight:.medium);content.addSubview(l)}
        label("浅色背景 · 原生视频播放",18);label("深色背景 · 原生视频播放",580)
        let deskButton=NSButton(title:"透明桌面 显示/隐藏",target:self,action:#selector(toggleDesktop));deskButton.frame=NSRect(x:16,y:63,width:174,height:30);deskButton.bezelStyle = .rounded;content.addSubview(deskButton)
        let backgroundButton=NSButton(title:"桌面底板：无 / 浅 / 深",target:self,action:#selector(toggleBackdrop));backgroundButton.frame=NSRect(x:196,y:63,width:182,height:30);backgroundButton.bezelStyle = .rounded;content.addSubview(backgroundButton)
        let note=NSTextField(labelWithString:"完整重播用于检查播放；不代表首尾已做无缝循环。" );note.frame=NSRect(x:394,y:68,width:720,height:22);note.font = .systemFont(ofSize:12);content.addSubview(note)
        status.frame=NSRect(x:18,y:12,width:1100,height:42);status.font = .monospacedSystemFont(ofSize:12,weight:.regular);content.addSubview(status)
        window.center();window.makeKeyAndOrderFront(nil)
        let screen=NSScreen.main?.visibleFrame ?? NSRect(x:0,y:0,width:1440,height:900)
        desk=NSWindow(contentRect:NSRect(x:screen.maxX-520,y:screen.minY+28,width:500,height:410),styleMask:[.borderless],backing:.buffered,defer:false)
        desk.title="雪糕透明桌面视频";desk.isOpaque=false;desk.backgroundColor = .clear;desk.hasShadow=false;desk.level = .floating;desk.ignoresMouseEvents=true;desk.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary]
        desk.contentView=desktop;desk.orderFrontRegardless()
        for (i,v) in [left,right,desktop].enumerated(){v.video.player=players[i];players[i].isMuted=true;players[i].actionAtItemEnd = .pause}
        NSApplication.shared.activate(ignoringOtherApps:true)
    }
    func loadGeometry(){
        let g=readJSON(work.appendingPathComponent("geometry.json"))
        if let a=g["shots"] as? [[String:Any]]{geometries=Dictionary(uniqueKeysWithValues:a.compactMap{r in guard let id=r["shot"] as? String else{return nil};return(id,r)})}
        else if let d=g["shots"] as? [String:Any]{geometries=d}else{geometries=g}
        let ref=refs[current]
        var scale:Double
        var foot:[Double]
        let changed=Set(["S09","S17","S24","S25","S26"])
        if let g=geometries[selectedID] as? [String:Any],let boundHash=g["input_sha256"] as? String,!boundHash.isEmpty,boundHash==row["input_sha256"] as? String,let s=g["source_scale_to_points"] as? NSNumber,let f=pair(g["source_foot_px"]){
            scale=s.doubleValue;foot=f;geometryStatus=g["geometry_status"] as? String ?? "provisional";geometryNote=g["manual_note"] as? String ?? "";geometrySource="geometry.json"
        }else if !changed.contains(selectedID),let s=ref["source_scale"] as? NSNumber,let f=pair(ref["source_foot"]),let oldSize=pair(ref["source_size"]),abs(oldSize[0]/oldSize[1]-Double(size.width/size.height))<0.01 {
            scale=s.doubleValue/2;foot=f;geometryStatus="provisional";geometryNote="沿用旧参考尺寸与脚点，待新版视觉复验";geometrySource="T10 reference"
        }else{
            scale=min(310/Double(size.width),260/Double(size.height));foot=[Double(size.width)/2,Double(size.height)*0.88];geometryStatus="unverified";geometryNote="新画面临时等比展示，尺寸与脚点待标定";geometrySource="provisional fit"
        }
        for v in [left,right,desktop]{v.canvas=CGSize(width:Double(size.width)*scale,height:Double(size.height)*scale);v.foot=CGPoint(x:foot[0]*scale,y:foot[1]*scale);v.zoom=zoom;v.positionVideo()}
    }
    func load(_ index:Int){
        players.forEach{$0.pause()}
        if let o=endObserver{NotificationCenter.default.removeObserver(o);endObserver=nil}
        current=max(0,min(index,refs.count-1));popup.selectItem(at:current)
        let entries=readJSON(movies.appendingPathComponent("manifest.json"))["shots"] as? [[String:Any]] ?? []
        row=entries.first{($0["shot"] as? String)==selectedID} ?? [:]
        url=movies.appendingPathComponent(row["file"] as? String ?? selectedID+".mov")
        started=Date();firstReady=[nil,nil,nil];readySeen=[false,false,false];samples=0;completedPlays=0;progressSamples=[];currentErrors=[];paused=false;pauseButton.title="暂停"
        guard FileManager.default.fileExists(atPath:url.path) else {fail("\(selectedID) 视频尚未生成：\(url.lastPathComponent)");return}
        sourceHash=sha(url)
        let asset=AVURLAsset(url:url)
        guard let track=asset.tracks(withMediaType:.video).first else{fail("\(selectedID) 无视频轨");return}
        size=track.naturalSize;duration=CMTimeGetSeconds(track.timeRange.duration);containsAlpha=track.hasMediaCharacteristic(.containsAlphaChannel)
        guard containsAlpha else{fail("\(selectedID) 没有透明通道，停止巡检");return}
        loadGeometry()
        for (i,p) in players.enumerated(){let item=AVPlayerItem(asset:AVURLAsset(url:url));p.replaceCurrentItem(with:item);p.isMuted=true;[left,right,desktop][i].video.player=p}
        if let master=players[0].currentItem {endObserver=NotificationCenter.default.addObserver(forName:.AVPlayerItemDidPlayToEndTime,object:master,queue:.main){[weak self]_ in self?.ended()}}
        info.stringValue="\(selectedID) · \(Int(size.width))×\(Int(size.height)) · \(String(format:"%.3f",duration))s · HEVC Alpha · \(zoom==1 ? "1×":"2×") · \(geometryNote)"
        players.forEach{$0.play()};writeLog();tick()
    }
    func fail(_ text:String){
        currentErrors.append(text);errors.append(text);players.forEach{$0.pause()};auditing=false;triple=false;paused=true;status.stringValue="停止：\(text)";writeLog()
    }
    func tick(){
        guard currentErrors.isEmpty else{return}
        samples += 1
        for (i,surface) in [left,right,desktop].enumerated(){
            if surface.video.isReadyForDisplay {readySeen[i]=true;if firstReady[i]==nil {firstReady[i]=Date().timeIntervalSince(started)*1000}}
            if let e=players[i].currentItem?.error{fail("\(selectedID) 播放错误：\(e.localizedDescription)");return}
        }
        let t=CMTimeGetSeconds(players[0].currentTime())
        if t.isFinite && progressSamples.count<60 {progressSamples.append(t)}
        if !paused && Date().timeIntervalSince(started)>15 && !readySeen.allSatisfy({$0}) {fail("\(selectedID) 有视频层未就绪，不能确认实际显示");return}
        let mode=auditing ? "全套巡检 \(results.count+1)/28":(triple ? "当前镜三遍":"手动复看")
        status.stringValue="\(mode) · \(selectedID) \(String(format:"%.2f",t))/\(String(format:"%.2f",duration)) s · 完整播放 \(completedPlays) 次 · 显示就绪 浅/深/桌面：\(readySeen.map{$0 ? "是":"否"}.joined(separator:"/"))\n几何：\(geometryStatus)；媒体时钟与显示就绪不等同于硬件帧率测量。"
        if samples % 5 == 0 {writeLog()}
    }
    func ended(){
        tick();guard currentErrors.isEmpty else{return}
        completedPlays += 1
        guard readySeen.allSatisfy({$0}) else{fail("\(selectedID) 视频结束但没有确认全部三个视频层可见");return}
        if auditing {
            results.append(result())
            if current+1<refs.count {writeLog();load(current+1)}
            else{auditing=false;auditComplete=true;players.forEach{$0.pause()};paused=true;pauseButton.title="播放";writeLog();status.stringValue="全套巡检完成：28/28 条透明视频均完整播放，三个视频层就绪。动作接续与细毛边缘仍需视觉检查。"}
        }else if triple && completedPlays>=3 {
            triple=false;players.forEach{$0.pause()};paused=true;pauseButton.title="播放";writeLog();status.stringValue="\(selectedID) 已完整播放 3 次。重复整条视频不代表无缝循环。"
        }else{restartPlayers()}
    }
    func restartPlayers(){for p in players{p.seek(to:.zero,toleranceBefore:.zero,toleranceAfter:.zero){ok in if ok {p.play()}}};writeLog()}
    func result()->[String:Any]{
        let layers=[left,right,desktop].map{$0.diagnostics()}
        var r:[String:Any]=[:]
        r["shot"]=selectedID;r["file"]=url.path;r["sha256"]=sourceHash
        r["pixel_size"]=[size.width,size.height];r["duration_s"]=duration;r["contains_alpha"]=containsAlpha
        r["complete_plays"]=completedPlays;r["ready_seen"]=readySeen
        r["first_ready_ms"]=firstReady.map{value -> Any in if let value{return value}else{return NSNull()}}
        r["layers"]=layers;r["timer_samples"]=samples;r["time_samples"]=progressSamples;r["errors"]=currentErrors
        r["geometry_status"]=geometryStatus;r["geometry_source"]=geometrySource;r["geometry_note"]=geometryNote
        r["display_size_points"]=[left.canvas.width,left.canvas.height];r["display_foot_points"]=[left.foot.x,left.foot.y];r["zoom"]=zoom
        return r
    }
    func writeLog(){
        var payload:[String:Any]=[:]
        payload["renderer_revision"]="explicit_hosting_layer_2026_12_03"
        payload["updated_at"]=ISO8601DateFormatter().string(from:Date());payload["audit_started_at"]=ISO8601DateFormatter().string(from:auditStarted)
        payload["audit_running"]=auditing;payload["audit_complete"]=auditComplete;payload["required_shots"]=28
        payload["completed_shots"]=results.count;payload["complete_plays_required_per_shot"]=1
        payload["method"]="Actual AVPlayerLayer transparent MOV playback on light/dark surfaces and a transparent native desktop window. Whole-clip replay, not seamless-loop certification. Timer and readyForDisplay observations are not display refresh-rate measurements."
        payload["errors"]=errors;payload["shots"]=results;payload["current"]=result()
        writeJSON(payload,work.appendingPathComponent("playback.json"))
        if auditComplete {writeJSON(payload,work.appendingPathComponent("playback_full_audit.json"))}
        if !triple && completedPlays>=3 {writeJSON(result(),work.appendingPathComponent("playback_\(selectedID)_three_replays.json"))}
    }
    @objc func selectShot(){auditing=false;triple=false;load(popup.indexOfSelectedItem)}
    @objc func previous(){auditing=false;triple=false;load((current+refs.count-1)%refs.count)}
    @objc func next(){auditing=false;triple=false;load((current+1)%refs.count)}
    @objc func refresh(){auditing=false;triple=false;load(current)}
    @objc func togglePause(){paused.toggle();pauseButton.title=paused ? "播放":"暂停";if paused{players.forEach{$0.pause()}}else{if CMTimeGetSeconds(players[0].currentTime())>=duration-0.02{restartPlayers()}else{players.forEach{$0.play()}}};writeLog()}
    @objc func toggleZoom(){zoom=zoom==1 ? 2:1;for v in [left,right,desktop]{v.zoom=zoom;v.positionVideo()};info.stringValue="\(selectedID) · \(Int(size.width))×\(Int(size.height)) · HEVC Alpha · \(zoom==1 ? "1×":"2×") · \(geometryNote)";writeLog()}
    @objc func toggleDesktop(){desktopVisible.toggle();if desktopVisible{desk.orderFrontRegardless()}else{desk.orderOut(nil)};writeLog()}
    @objc func toggleBackdrop(){desktopBackdrop=(desktopBackdrop+1)%3;desktop.fill=desktopBackdrop==0 ? .clear:(desktopBackdrop==1 ? NSColor(calibratedWhite:0.95,alpha:1):NSColor(calibratedWhite:0.10,alpha:1));writeLog()}
    @objc func startAudit(){results=[];errors=[];auditComplete=false;auditing=true;triple=false;auditStarted=Date();zoom=1;load(0)}
    @objc func startTriple(){auditing=false;triple=true;load(current)}
    func windowWillClose(_ notification:Notification){players.forEach{$0.pause()};writeLog();NSApplication.shared.terminate(nil)}
    func applicationWillTerminate(_ notification:Notification){timer?.invalidate();players.forEach{$0.pause()};writeLog()}
}

let app=NSApplication.shared
app.setActivationPolicy(.regular)
let delegate=Preview()
app.delegate=delegate
app.run()
