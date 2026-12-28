# Shared by the app, isolated checks and the offscreen demo. Source from the repository root.
workspace_support=(scripts/USBCat.swift src/main/swift/{USBWatch,SizeIndex,ImportedPreviews,PhoneStream,TransferBatch,TransferQueue,FavoriteFolders,PhotoSetup,SidebarCat,AppHelp,HelpPlayer,ScreenMoorMark}.swift)
workspace_sources=("${workspace_support[@]}" src/main/swift/{DesktopModel,PhoneBrowser,FileTable,WorkspaceView,ScreenMoor}.swift)
workspace_tests=(src/test/swift/{PhoneStreamTest,GalleryInteractionTest,FileInteractionTest,TransferQueueTest,DesktopTest}.swift)
screenmoor_version=2.0.0-dev.5
backend_sources=(src/main/swift/USBWatch.swift src/main/swift/Backend{Core,Types,Channel,Workspace,Jobs,Mirror,Socket,MCP,Device,Metrics,Files,Transfers,MTP,Gallery,Photos}.swift)
backend_tests=(src/test/swift/Backend{Device,Metrics,MTP,Files,Photos,MCP,Workspace}Test.swift)
mirror_views=(src/main/swift/NativeMirror{Input,Overlay,Window}.swift)
mirror_sources=("${mirror_views[@]}" src/main/swift/NativeMirror{App,Session,Device,SDK,Transport,Control,Fallback,Gestures,Video,Playout}.swift)
