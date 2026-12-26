# 透明视频素材

S01–S28 为 HEVC with Alpha 无声视频，共 4,228 帧。原始照片、制作母版和个人验收文字不随示例分发。

[manifest.json](manifest.json) 记录视频属性和文件摘要，[acceptance.json](acceptance.json) 绑定已验收版本，[geometry.json](../verification/T11/video_batch/geometry.json) 提供源素材的定位依据。在仓库根目录执行 `python -X utf8 -B client/Scripts/sync_assets.py` 检查完整性。实际交互区间由 [AnimationPlaybackProfile.swift](../client/Sources/AnimationPlaybackProfile.swift) 定义。

仅待机与摸头、待机与拎起需要自然过渡。S14、S16、S17、S19、S26 有局部耳尾出画，沿用已验收版本。
