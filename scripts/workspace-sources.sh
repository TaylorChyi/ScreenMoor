# Shared by the app, isolated checks and the offscreen demo. Source from the repository root.
workspace_support=(scripts/USBCat.swift src/main/swift/{USBWatch,SizeIndex,ImportedPreviews,PhoneStream,TransferBatch,TransferQueue,FavoriteFolders,PhotoSetup,SidebarCat,AppHelp,HelpPlayer,ScreenMoorMark}.swift)
workspace_sources=("${workspace_support[@]}" src/main/swift/{DesktopModel,PhoneBrowser,FileTable,WorkspaceView,ScreenMoor}.swift)
workspace_tests=(src/test/swift/{PhoneStreamTest,GalleryInteractionTest,FileInteractionTest,TransferQueueTest,DesktopTest}.swift)
mirror_video_source=src/main/swift/MirrorVideo.swift
mirror_views=(src/main/swift/NativeMirror{Input,Overlay,Window}.swift)
mirror_sources=("${mirror_views[@]}" src/main/swift/NativeMirror{App,Session,Device,Gestures,Video,Playout}.swift)
