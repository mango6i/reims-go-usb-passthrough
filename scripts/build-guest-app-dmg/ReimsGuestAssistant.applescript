-- SPDX-License-Identifier: Apache-2.0
use framework "Foundation"
use framework "AppKit"
use framework "ServiceManagement"
use scripting additions

property mainWindow : missing value
property statusLabel : missing value
property usbLabel : missing value
property hostUsbLabel : missing value
property connectPhoneButton : missing value
property releasePhoneButton : missing value
property usbHostState : "none"
property usbTask : missing value
property usbLog : missing value
property usbTicks : 0
property deviceListLabel : missing value
property deviceListView : missing value
property usbRows : {"scanning"}
property usbNames : missing value
property usbNameTask : missing value
property usbNameLog : missing value
property usbNameRows : {}
property nextUsbNameCheck : 0
property detailsView : missing value
property progressView : missing value
property controls : {}
property activeTask : missing value
property activeLog : missing value
property activeAction : ""
property resourcesPath : ""
property bundleVersion : missing value
property loginItemButton : missing value
property authorHomepage : "https://github.com/mango6i/reims-go-usb-passthrough"
property updateStatus : missing value
property updateButton : missing value
property updateTask : missing value
property updateLog : missing value
-- The host asks for a disk unmount before it drops the USB/IP route, so a
-- mounted U disk is not lost as if it was unplugged.
property assistantHeartbeat : 0
property ejectTask : missing value
property ejectLog : missing value
property ejectNonce : ""
property ejectAnsweredLoaded : false
property ejectAnsweredNonces : {}

on run
    my showMainWindow()
end run

on reopen
    my showMainWindow()
end reopen

on showMainWindow()
    if mainWindow is missing value then
        set resourcesPath to (POSIX path of (path to me)) & "Contents/Resources/ReimsScripts/"
        set cocoa to current application
        set iconPath to cocoa's NSBundle's mainBundle()'s pathForResource:"applet" ofType:"icns"
        if iconPath is not missing value then
            set appIcon to cocoa's NSImage's alloc()'s initWithContentsOfFile:iconPath
            if appIcon is not missing value then cocoa's NSApp's setApplicationIconImage:appIcon
        end if
        my createWindow()
        my checkConnection:me
        my startUpdateCheck()
    end if
    my refreshLoginItem()
    mainWindow's makeKeyAndOrderFront:me
    current application's NSApp's activateIgnoringOtherApps:true
    my startUsbCheck()
end showMainWindow

on createWindow()
    set cocoa to current application
    set windowStyle to (cocoa's NSWindowStyleMaskTitled as integer) + (cocoa's NSWindowStyleMaskClosable as integer) + (cocoa's NSWindowStyleMaskMiniaturizable as integer)
    set mainWindow to cocoa's NSWindow's alloc()'s initWithContentRect:(cocoa's NSMakeRect(0, 0, 648, 534)) styleMask:windowStyle backing:(cocoa's NSBackingStoreBuffered) defer:false
    mainWindow's setTitle:"USB直通助手"
    mainWindow's setReleasedWhenClosed:false
    mainWindow's |center|()
    set rootView to mainWindow's contentView()
    set bodyView to cocoa's NSView's alloc()'s initWithFrame:(cocoa's NSMakeRect(0, 29, 648, 505))
    rootView's addSubview:bodyView

    bodyView's addSubview:(my labelAt("虚拟机连接", 26, 448, 127, 31, 24, true))
    set bundleVersion to cocoa's NSBundle's mainBundle()'s objectForInfoDictionaryKey:"CFBundleShortVersionString"
    if bundleVersion is not missing value then
        bodyView's addSubview:(my labelAt("v" & (bundleVersion as text), 155, 451, 215, 22, 13, false))
    end if
    set loginItemButton to cocoa's NSButton's checkboxWithTitle:"登录时自动启动" target:me action:"toggleLoginItem:"
    loginItemButton's setFrame:(cocoa's NSMakeRect(496, 447, 127, 28))
    loginItemButton's setToolTip:"登录虚拟机的 macOS 后自动打开 USB 直通助手。"
    bodyView's addSubview:loginItemButton
    bodyView's addSubview:(my labelAt("检查 USB 和网络，管理剪贴板与共享目录。", 27, 420, 594, 21, 13, false))
    set usbLabel to my labelAt("正在检查 USB…", 27, 396, 341, 19, 13, true)
    bodyView's addSubview:usbLabel
    set hostUsbLabel to my labelAt("", 27, 371, 594, 20, 13, false)
    bodyView's addSubview:hostUsbLabel
    set connectPhoneButton to my buttonAt("连接 iPhone", 372, 389, 124, "connectPhone:")
    set releasePhoneButton to my buttonAt("释放 iPhone", 499, 389, 124, "releasePhone:")
    bodyView's addSubview:connectPhoneButton
    bodyView's addSubview:releasePhoneButton
    releasePhoneButton's setEnabled:false

    set checkButton to my buttonAt("检查 USB 与网络", 24, 328, 197, "checkConnection:")
    set repairButton to my buttonAt("安装或修复 Guest Tools", 225, 328, 197, "repairTools:")
    set shareButton to my buttonAt("打开共享目录", 426, 328, 197, "openShare:")
    set controls to {checkButton, repairButton, shareButton}
    repeat with actionButton in controls
        bodyView's addSubview:(contents of actionButton)
    end repeat
    checkButton's setKeyEquivalent:(character id 13)
    bodyView's addSubview:(my labelAt("Guest Tools 提供剪贴板互通、共享目录和防休眠。首次使用或功能失效时可安装或修复。", 27, 306, 594, 19, 12, false))

    set deviceListLabel to my labelAt("已连接的 USB 设备", 27, 276, 596, 24, 15, true)
    bodyView's addSubview:deviceListLabel
    set deviceListView to my addTextPane(bodyView, 194, 76)
    deviceListView's setAccessibilityLabel:"已连接的 USB 设备"
    set usbNames to cocoa's NSDictionary's dictionary()
    my showUsbDevices()

    set statusLabel to my labelAt("设备检查", 27, 159, 566, 24, 15, true)
    bodyView's addSubview:statusLabel
    set progressView to cocoa's NSProgressIndicator's alloc()'s initWithFrame:(cocoa's NSMakeRect(601, 164, 16, 16))
    progressView's setStyle:(cocoa's NSProgressIndicatorStyleSpinning)
    progressView's setControlSize:(cocoa's NSControlSizeSmall)
    progressView's setDisplayedWhenStopped:false
    bodyView's addSubview:progressView

    set detailsView to my addTextPane(bodyView, 25, 123)

    set authorButton to cocoa's NSButton's buttonWithTitle:"作者主页" target:me action:"openAuthor:"
    set authorStyle to cocoa's NSDictionary's dictionaryWithObjects:{cocoa's NSColor's linkColor(), 1} forKeys:{cocoa's NSForegroundColorAttributeName, cocoa's NSUnderlineStyleAttributeName}
    set blueTitle to cocoa's NSAttributedString's alloc()'s initWithString:"作者主页" attributes:authorStyle
    authorButton's setAttributedTitle:blueTitle
    authorButton's setBordered:false
    authorButton's setFrame:(cocoa's NSMakeRect(26, 16, 58, 22))
    rootView's addSubview:authorButton

    set updateStatus to my labelAt("", 103, 16, 389, 22, 12, false)
    rootView's addSubview:updateStatus
    set updateButton to my buttonAt("检查更新", 501, 10, 122, "checkForUpdates:")
    rootView's addSubview:updateButton
end createWindow

on refreshLoginItem()
    set cocoa to current application
    set loginServiceObject to cocoa's SMAppService's mainAppService()
    set serviceStatus to loginServiceObject's status() as integer
    if serviceStatus = (cocoa's SMAppServiceStatusEnabled as integer) then
        loginItemButton's setState:(cocoa's NSControlStateValueOn)
    else
        loginItemButton's setState:(cocoa's NSControlStateValueOff)
    end if
    return serviceStatus
end refreshLoginItem

on toggleLoginItem:sender
    set cocoa to current application
    set startAtLogin to ((sender's state() as integer) = (cocoa's NSControlStateValueOn as integer))
    set loginServiceObject to cocoa's SMAppService's mainAppService()
    if startAtLogin then
        loginServiceObject's registerAndReturnError:(missing value)
    else
        loginServiceObject's unregisterAndReturnError:(missing value)
    end if
    set serviceStatus to my refreshLoginItem()
    if serviceStatus = (cocoa's SMAppServiceStatusRequiresApproval as integer) then
        my showResult("登录启动需要确认", "请在「系统设置 → 通用 → 登录项与扩展」确认 USB 直通助手。")
    else if ((serviceStatus = (cocoa's SMAppServiceStatusEnabled as integer)) is startAtLogin) then
        if startAtLogin then
            my showResult("登录启动已启用", "下次登录虚拟机的 macOS 时会自动打开 USB 直通助手。")
        else
            my showResult("登录启动已关闭", "可在需要时从「应用程序」手动打开助手。")
        end if
    else
        my showResult("登录启动设置未生效", "请将助手安装到「应用程序」，重新打开后再试。")
    end if
end toggleLoginItem:

on openAuthor:sender
    set cocoa to current application
    set homepageURL to cocoa's NSURL's URLWithString:authorHomepage
    if not ((cocoa's NSWorkspace's sharedWorkspace()'s openURL:homepageURL) as boolean) then
        my showResult("无法打开作者主页", authorHomepage)
    end if
end openAuthor:

on checkForUpdates:sender
    my startUpdateCheck()
end checkForUpdates:

on startUpdateCheck()
    if updateTask is not missing value then return
    if bundleVersion is missing value then return
    updateButton's setEnabled:false
    updateStatus's setStringValue:"正在检查 GitHub 更新…"
    try
        set {updateTask, updateLog} to my launchProbe("check-update.sh", quoted form of (bundleVersion as text))
    on error
        my finishUpdateCheck("无法启动更新检查。")
    end try
end startUpdateCheck

on pollUpdateCheck()
    if updateTask is missing value then return
    if updateTask's isRunning() as boolean then return
    set cocoa to current application
    set summaryText to "更新检查未完成。"
    try
        set outputText to cocoa's NSString's stringWithContentsOfFile:updateLog encoding:(cocoa's NSUTF8StringEncoding) |error|:(missing value)
        if outputText is not missing value and (outputText as text) is not "" then
            set summaryText to paragraph 1 of (outputText as text)
        end if
    end try
    my finishUpdateCheck(summaryText)
end pollUpdateCheck

on finishUpdateCheck(summaryText)
    updateStatus's setStringValue:summaryText
    updateStatus's setToolTip:summaryText
    updateButton's setEnabled:true
    set updateTask to missing value
    if updateLog is not missing value then
        (current application's NSFileManager's defaultManager())'s removeItemAtPath:updateLog |error|:(missing value)
        set updateLog to missing value
    end if
end finishUpdateCheck

on addTextPane(bodyView, y, paneHeight)
    set cocoa to current application
    set detailRect to cocoa's NSMakeRect(26, y, 596, paneHeight)
    set scrollBox to cocoa's NSScrollView's alloc()'s initWithFrame:detailRect
    scrollBox's setHasVerticalScroller:true
    scrollBox's setAutohidesScrollers:true
    scrollBox's setBorderType:(cocoa's NSBezelBorder)
    set textPane to cocoa's NSTextView's alloc()'s initWithFrame:(cocoa's NSMakeRect(0, 0, 596, paneHeight - 2))
    textPane's setFont:(cocoa's NSFont's systemFontOfSize:13)
    textPane's setEditable:false
    textPane's setSelectable:true
    textPane's setVerticallyResizable:true
    textPane's setHorizontallyResizable:false
    textPane's setAutoresizingMask:(cocoa's NSViewWidthSizable)
    textPane's setTextContainerInset:(cocoa's NSMakeSize(12, 10))
    (textPane's textContainer())'s setWidthTracksTextView:true
    scrollBox's setDocumentView:textPane
    bodyView's addSubview:scrollBox
    return textPane
end addTextPane

on labelAt(titleText, x, y, viewWidth, viewHeight, fontSize, emphasized)
    set cocoa to current application
    set viewLabel to cocoa's NSTextField's labelWithString:titleText
    viewLabel's setFrame:(cocoa's NSMakeRect(x, y, viewWidth, viewHeight))
    if emphasized then
        viewLabel's setFont:(cocoa's NSFont's boldSystemFontOfSize:fontSize)
    else
        viewLabel's setFont:(cocoa's NSFont's systemFontOfSize:fontSize)
        viewLabel's setTextColor:(cocoa's NSColor's secondaryLabelColor())
    end if
    return viewLabel
end labelAt

on buttonAt(titleText, x, y, viewWidth, selectorName)
    set cocoa to current application
    set actionButton to cocoa's NSButton's buttonWithTitle:titleText target:me action:selectorName
    actionButton's setFrame:(cocoa's NSMakeRect(x, y, viewWidth, 34))
    actionButton's setBezelStyle:(cocoa's NSBezelStyleRounded)
    return actionButton
end buttonAt

on checkConnection:sender
    set nextUsbNameCheck to 0
    my startUsbCheck()
    my startTask("检查 USB 与网络", "/bin/sh " & quoted form of (resourcesPath & "diagnose.sh") & " network")
end checkConnection:

on connectPhone:sender
    my requestUsb("发送连接请求", "connect")
end connectPhone:

on releasePhone:sender
    my requestUsb("发送释放请求", "release")
end releasePhone:

on requestUsb(actionText, actionCode)
    my startTask(actionText, "/bin/sh " & quoted form of (resourcesPath & "iphone-session.sh") & " " & actionCode)
end requestUsb

on startUsbCheck()
    if usbTask is not missing value then return
    set usbTicks to 2
    try
        set {usbTask, usbLog} to my launchProbe("iphone-session.sh", "status")
    on error
        my updateUsbRows({"unavailable"})
    end try
end startUsbCheck

on launchProbe(scriptName, probeAction)
    set cocoa to current application
    set uniqueId to cocoa's NSUUID's UUID()'s UUIDString() as text
    set logPath to (cocoa's NSTemporaryDirectory() as text) & "reims-guest-usb-" & uniqueId
    set probeCommand to "umask 077; /bin/sh " & quoted form of (resourcesPath & scriptName) & " " & probeAction & " >" & quoted form of logPath
    set probeTask to cocoa's NSTask's launchedTaskWithLaunchPath:"/bin/sh" arguments:{"-c", probeCommand}
    return {probeTask, logPath}
end launchProbe

on refreshUsbStatus()
    if usbTask is not missing value then
        if (usbTask's isRunning() as boolean) then return
        try
            set cocoa to current application
            if (usbTask's terminationStatus() as integer) is not 0 then error "USB probe failed"
            set outputText to cocoa's NSString's stringWithContentsOfFile:usbLog encoding:(cocoa's NSUTF8StringEncoding) |error|:(missing value)
            if outputText is missing value then error "USB probe returned no result"
            set statusLines to paragraphs of (outputText as text)
            if (count statusLines) < 3 then error "USB probe returned an incomplete result"
            hostUsbLabel's setStringValue:(item 1 of statusLines)
            set usbHostState to item 2 of statusLines
            set detectedRows to {}
            repeat with deviceRow in items 3 thru -1 of statusLines
                if (contents of deviceRow) is not "" then set end of detectedRows to contents of deviceRow
            end repeat
            my updateUsbRows(detectedRows)
            my updateUsbControls()
        on error
            my updateUsbRows({"unavailable"})
            hostUsbLabel's setStringValue:""
            set usbHostState to "none"
            my updateUsbControls()
        end try
        my discardUsbCheck()
    else if mainWindow is not missing value then
        if (mainWindow's isVisible() as boolean) then
            if usbTicks = 0 then
                my startUsbCheck()
            else
                set usbTicks to usbTicks - 1
            end if
        end if
    end if
end refreshUsbStatus

on discardUsbCheck()
    set usbTask to missing value
    if usbLog is not missing value then
        (current application's NSFileManager's defaultManager())'s removeItemAtPath:usbLog |error|:(missing value)
        set usbLog to missing value
    end if
end discardUsbCheck

on updateUsbRows(detectedRows)
    if usbRows = detectedRows then return
    set usbRows to detectedRows
    set nextUsbNameCheck to 0
    my showUsbDevices()
end updateUsbRows

on usbFields(deviceRow)
    set valueString to current application's NSString's stringWithString:deviceRow
    return (valueString's componentsSeparatedByString:(character id 9)) as list
end usbFields

on showUsbDevices()
    set cocoa to current application
    set listText to cocoa's NSMutableArray's array()
    repeat with deviceRow in usbRows
        set fields to my usbFields(contents of deviceRow)
        if (count fields) = 3 then
            set {deviceKind, deviceIdentifier, virtualPort} to fields
            set displayName to usbNames's objectForKey:deviceIdentifier
            if displayName is missing value then
                if deviceKind = "iphone" then
                    set displayName to "iPhone"
                else if deviceKind = "ipad" then
                    set displayName to "iPad"
                else if deviceKind = "ipod" then
                    set displayName to "iPod"
                else if deviceKind = "recovery" then
                    set displayName to "Apple 设备 · 恢复模式"
                else if deviceKind = "dfu" then
                    set displayName to "Apple 设备 · DFU 模式"
                else
                    set displayName to "Apple 移动设备"
                end if
                if virtualPort is not "-" then set displayName to displayName & " · 虚拟 USB 端口 " & virtualPort
            end if
            listText's addObject:displayName
        end if
    end repeat

    set deviceCount to listText's |count|() as integer
    set heading to "已连接的 USB 设备"
    if deviceCount > 0 then
        usbLabel's setStringValue:("USB 已连接 · " & deviceCount & " 台设备")
        set heading to heading & "（" & deviceCount & "）"
        set displayText to listText's componentsJoinedByString:linefeed
    else if usbRows = {"scanning"} then
        set displayText to "正在检查 macOS USB 设备…"
    else if usbRows = {"absent"} then
        usbLabel's setStringValue:"USB 未连接"
        set heading to heading & "（0）"
        set displayText to "当前没有 Apple 移动设备连接到这台虚拟机。"
    else
        set displayText to "暂时无法读取 macOS 的 USB 状态。"
        usbLabel's setStringValue:"USB 状态暂不可用"
    end if
    deviceListLabel's setStringValue:heading
    if (deviceListView's |string|() as text) is not (displayText as text) then
        deviceListView's setString:displayText
    end if
end showUsbDevices

on refreshUsbNames()
    set cocoa to current application
    if usbNameTask is not missing value then
        if (usbNameTask's isRunning() as boolean) then return
        if usbNameRows = usbRows and (usbNameTask's terminationStatus() as integer) = 0 then
            try
                set nameData to cocoa's NSData's dataWithContentsOfFile:usbNameLog
                set names to my readUsbNames(nameData)
                if names is not missing value then
                    set usbNames to names
                    my showUsbDevices()
                end if
            end try
        end if
        (cocoa's NSFileManager's defaultManager())'s removeItemAtPath:usbNameLog |error|:(missing value)
        set usbNameTask to missing value
        set usbNameLog to missing value
    end if

    if not (mainWindow's isVisible() as boolean) then return
    set nowSeconds to cocoa's NSProcessInfo's processInfo()'s systemUptime() as real
    if nowSeconds < nextUsbNameCheck then return
    repeat with deviceRow in usbRows
        set fields to my usbFields(contents of deviceRow)
        if (count fields) = 3 and item 2 of fields is not "-" then
            set nextUsbNameCheck to nowSeconds + 30
            set usbNameRows to usbRows
            try
                set {usbNameTask, usbNameLog} to my launchProbe("diagnose.sh", "xcode-devices")
            end try
            return
        end if
    end repeat
end refreshUsbNames

on readUsbNames(nameData)
    set cocoa to current application
    if nameData is missing value then return missing value
    set devices to cocoa's NSJSONSerialization's JSONObjectWithData:nameData options:0 |error|:(missing value)
    if devices is missing value then return missing value
    if not (devices's isKindOfClass:(cocoa's NSArray)) as boolean then return missing value
    set resultNames to cocoa's NSMutableDictionary's dictionary()
    repeat with i from 0 to ((devices's |count|() as integer) - 1)
        set deviceInfo to devices's objectAtIndex:i
        try
            set platformName to my deviceText(deviceInfo's objectForKey:"platform")
            if platformName = "com.apple.platform.iphoneos" and not ((deviceInfo's objectForKey:"simulator") as boolean) then
                set keyName to (deviceInfo's objectForKey:"identifier")'s lowercaseString()'s stringByReplacingOccurrencesOfString:"-" withString:""
                set phoneName to my deviceText(deviceInfo's objectForKey:"name")
                set phoneModel to my deviceText(deviceInfo's objectForKey:"modelName")
                set phoneModel to ((cocoa's NSString's stringWithString:phoneModel)'s componentsSeparatedByString:" (Model ")'s firstObject() as text
                if phoneName = "" then
                    set phoneName to phoneModel
                else if phoneModel is not "" and phoneName does not contain phoneModel then
                    set phoneName to phoneName & " · " & phoneModel
                end if
                if phoneName is not "" then
                    set phoneOS to my deviceText(deviceInfo's objectForKey:"operatingSystemVersion")
                    if phoneOS is not "" then
                        if phoneModel begins with "iPad" then
                            set osLabel to "iPadOS"
                        else
                            set osLabel to "iOS"
                        end if
                        if phoneOS does not begin with osLabel then set phoneOS to osLabel & " " & phoneOS
                        set phoneName to phoneName & " · " & phoneOS
                    end if
                    set transport to my deviceText(deviceInfo's objectForKey:"interface")
                    if transport = "usb" or (resultNames's objectForKey:keyName) is missing value then
                        resultNames's setObject:phoneName forKey:keyName
                    end if
                end if
            end if
        end try
    end repeat
    return resultNames
end readUsbNames

on deviceText(textValue)
    set cocoa to current application
    if textValue is missing value then return ""
    if not (textValue's isKindOfClass:(cocoa's NSString)) as boolean then return ""
    set parts to textValue's componentsSeparatedByCharactersInSet:(cocoa's NSCharacterSet's controlCharacterSet())
    return ((parts's componentsJoinedByString:" ")'s stringByTrimmingCharactersInSet:(cocoa's NSCharacterSet's whitespaceAndNewlineCharacterSet())) as text
end deviceText

on updateUsbControls()
    connectPhoneButton's setEnabled:(activeTask is missing value and usbHostState is not "active")
    releasePhoneButton's setEnabled:(activeTask is missing value and usbHostState is "active")
end updateUsbControls

on repairTools:sender
    my startTask("安装或修复工具", "REIMS_GUEST_DEFER_BRIDGE_CHECK=1 /bin/sh " & quoted form of (resourcesPath & "Install-Reims-Tools.command"))
end repairTools:

on openShare:sender
    try
        do shell script "/usr/bin/open \"$HOME/Desktop/ReimsShare\""
        my showResult("已打开共享目录", "可以在访达中读写 ReimsShare。")
    on error
        my showResult("共享目录暂不可用", "请先点击「安装或修复 Guest Tools」，然后重试。")
    end try
end openShare:

on startTask(actionText, commandText)
    if activeTask is not missing value then return
    set cocoa to current application
    try
        set uniqueId to cocoa's NSUUID's UUID()'s UUIDString() as text
        set activeLog to (cocoa's NSTemporaryDirectory() as text) & "reims-guest-" & uniqueId
        set activeAction to actionText
        my showResult(actionText & "…", "正在运行，请稍候。")
        repeat with actionButton in controls
            (contents of actionButton)'s setEnabled:false
        end repeat
        progressView's startAnimation:me
        set activeTask to cocoa's NSTask's launchedTaskWithLaunchPath:"/bin/sh" arguments:{"-c", "umask 077; " & commandText & " >" & quoted form of activeLog & " 2>&1"}
        my updateUsbControls()
    on error errText
        my finishTask(false, errText)
    end try
end startTask

on idle
    try
        my refreshAssistantHeartbeat()
    on error errText
        my appendEjectLog("heartbeat failed: " & errText)
    end try
    try
        my refreshEjectRequest()
    on error errText
        my appendEjectLog("eject request failed: " & errText)
    end try
    my refreshUsbStatus()
    my pollUpdateCheck()
    try
        my refreshUsbNames()
    end try
    try
        if activeTask is not missing value then
            if not (activeTask's isRunning() as boolean) then
                set outputString to current application's NSString's stringWithContentsOfFile:activeLog encoding:(current application's NSUTF8StringEncoding) |error|:(missing value)
                if outputString is missing value then set outputString to "没有可读取的输出。"
                my finishTask((activeTask's terminationStatus() as integer) = 0, outputString as text)
            end if
        end if
    on error errText
        my finishTask(false, errText)
    end try
    return 1
end idle

on finishTask(succeeded, resultText)
    set setStatus to activeAction & "完成"
    if not succeeded then set setStatus to activeAction & "失败"
    set activeTask to missing value
    if activeLog is not missing value then
        (current application's NSFileManager's defaultManager())'s removeItemAtPath:activeLog |error|:(missing value)
        set activeLog to missing value
    end if
    progressView's stopAnimation:me
    repeat with actionButton in controls
        (contents of actionButton)'s setEnabled:true
    end repeat
    my showResult(setStatus, resultText)
    my updateUsbControls()
    my startUsbCheck()
end finishTask

on refreshAssistantHeartbeat()
    set cocoa to current application
    -- systemUptime is monotonic, so the 20 s throttle survives clock changes.
    set nowSeconds to cocoa's NSProcessInfo's processInfo()'s systemUptime() as real
    if nowSeconds < assistantHeartbeat then return
    set assistantHeartbeat to nowSeconds + 20
    set versionText to "1.8"
    if bundleVersion is not missing value then set versionText to bundleVersion as text
    set stamp to do shell script "date +%s"
    my writeShareFile("Reims-USB-Assistant.txt", "v1 " & versionText & " " & stamp & linefeed)
end refreshAssistantHeartbeat

on refreshEjectRequest()
    set cocoa to current application
    if ejectTask is not missing value then
        if (ejectTask's isRunning() as boolean) then return
        set ejectStatus to ejectTask's terminationStatus() as integer
        set nonceText to ejectNonce
        set ejectTask to missing value
        if ejectLog is not missing value then
            (cocoa's NSFileManager's defaultManager())'s removeItemAtPath:ejectLog |error|:(missing value)
            set ejectLog to missing value
        end if
        set ejectNonce to ""
        if ejectStatus = 0 then
            my appendEjectLog(nonceText & " ejected")
            my sendEjectAck(nonceText, "ok")
        else
            my appendEjectLog(nonceText & " eject failed with status " & ejectStatus)
            my sendEjectAck(nonceText, "busy")
        end if
        return
    end if
    set requestInfo to my readEjectRequest()
    if requestInfo is missing value then return
    set {nonceText, idText} to requestInfo
    if my ejectAnswered(nonceText) then return
    set diskName to my findPassedThroughDisk(idText)
    if diskName is "none" then
        my rememberEjectNonce(nonceText)
        my appendEjectLog(nonceText & " no matching USB device")
        my sendEjectAck(nonceText, "missing")
    else if diskName is "" then
        my rememberEjectNonce(nonceText)
        my appendEjectLog(nonceText & " USB device exposes no disk media")
        my sendEjectAck(nonceText, "ok")
    else if diskName is not missing value then
        my rememberEjectNonce(nonceText)
        my appendEjectLog(nonceText & " ejecting " & diskName)
        my startDiskUnmount(diskName, nonceText)
    else
        my appendEjectLog(nonceText & " disk lookup failed for " & idText)
    end if
end refreshEjectRequest

-- ReimsShare syncs both ways every few seconds and never propagates
-- deletions, so stale request copies can come back with fresh timestamps.
-- Each request carries its own epoch and the newest unanswered one wins.
on readEjectRequest()
    set sharePath to my shareFolderPath()
    set listingText to ""
    try
        set listingText to do shell script "/bin/ls -1 " & quoted form of sharePath & " 2>/dev/null | /usr/bin/grep -E '^Reims-USB-Eject-request-[0-9a-f]{32}[.]txt$'"
    end try
    set nowStamp to (do shell script "date +%s") as integer
    set newestStamp to 0
    set newestRequest to missing value
    repeat with lineText in paragraphs of listingText
        set nameText to lineText as text
        set nonceText to my ejectRequestNonce(nameText)
        if nonceText is not "" and not (my ejectAnswered(nonceText)) then
            set requestText to missing value
            try
                set requestText to do shell script "cat " & quoted form of (sharePath & nameText)
            end try
            if requestText is not missing value then
                set parsedRequest to my parseEjectRequest(requestText)
                if parsedRequest is not missing value and (item 1 of parsedRequest) is nonceText then
                    if (item 3 of parsedRequest) > newestStamp then
                        set newestStamp to item 3 of parsedRequest
                        set newestRequest to {nonceText, item 2 of parsedRequest}
                    end if
                end if
            end if
        end if
    end repeat
    if newestRequest is missing value then return missing value
    -- Ignore requests left over from an earlier session.
    if newestStamp < (nowStamp - 600) then return missing value
    return newestRequest
end readEjectRequest

on ejectRequestName(nonceText)
    return "Reims-USB-Eject-request-" & nonceText & ".txt"
end ejectRequestName

on ejectAckName(nonceText)
    return "Reims-USB-Eject-ack-" & nonceText & ".txt"
end ejectAckName

on ejectRequestNonce(nameText)
    set nameString to nameText as text
    set prefixText to "Reims-USB-Eject-request-"
    set suffixText to ".txt"
    if (length of nameString) is not ((length of prefixText) + 36) then return ""
    if nameString does not start with prefixText then return ""
    if nameString does not end with suffixText then return ""
    set nonceText to text ((length of prefixText) + 1) thru ((length of prefixText) + 32) of nameString
    set hexChars to "0123456789abcdef"
    repeat with i from 1 to 32
        if hexChars does not contain (character i of nonceText) then return ""
    end repeat
    return nonceText
end ejectRequestNonce

on sendEjectAck(nonceText, resultText)
    if nonceText is "" then return
    try
        my writeShareFile(my ejectAckName(nonceText), "v1 " & nonceText & " " & resultText & linefeed)
        my appendEjectLog(nonceText & " answered " & resultText)
    on error errText
        my appendEjectLog(nonceText & " answer failed: " & errText)
    end try
    my removeAnsweredCopy(nonceText)
end sendEjectAck

-- The answer must stay in the share until sync uploads it; only the answered
-- request leaves, so it cannot be re-downloaded and answered again.
on removeAnsweredCopy(nonceText)
    set sharePath to my shareFolderPath()
    try
        do shell script "cd " & quoted form of sharePath & " && rm -f " & quoted form of my ejectRequestName(nonceText) & " && /usr/bin/find . -maxdepth 1 -name 'Reims-USB-Eject-ack-*.txt' -mmin +10 -delete 2>/dev/null; exit 0"
    end try
end removeAnsweredCopy

on ejectAnswered(nonceText)
    if ejectAnsweredLoaded is false then my loadEjectAnswered()
    return (ejectAnsweredNonces contains nonceText)
end ejectAnswered

on loadEjectAnswered()
    set ejectAnsweredLoaded to true
    set pathText to my ejectAnsweredPath()
    try
        set storedText to do shell script "cat " & quoted form of pathText
        set ejectAnsweredNonces to paragraphs of storedText
    on error
        set ejectAnsweredNonces to {}
    end try
end loadEjectAnswered

on rememberEjectNonce(nonceText)
    if nonceText is "" then return
    if ejectAnsweredLoaded is false then my loadEjectAnswered()
    if ejectAnsweredNonces contains nonceText then return
    set ejectAnsweredNonces to ({nonceText} & ejectAnsweredNonces)
    if (count ejectAnsweredNonces) > 80 then set ejectAnsweredNonces to items 1 thru 80 of ejectAnsweredNonces
    set joinedText to ""
    repeat with itemText in ejectAnsweredNonces
        set joinedText to joinedText & (itemText as text) & linefeed
    end repeat
    try
        do shell script "printf '%s' " & quoted form of joinedText & " > " & quoted form of (my ejectAnsweredPath())
    end try
end rememberEjectNonce

on ejectAnsweredPath()
    set folderPath to (POSIX path of (path to application support folder from user domain)) & "ReimsUsbAssistant"
    do shell script "mkdir -p " & quoted form of folderPath
    return folderPath & "/answered.txt"
end ejectAnsweredPath

on appendEjectLog(logText)
    set logPath to (POSIX path of (path to home folder)) & "Library/Logs/ReimsUsbAssistant.log"
    set stampText to do shell script "date '+%H:%M:%S'"
    try
        do shell script "printf '%s\n' " & quoted form of (stampText & " " & (logText as text)) & " >> " & quoted form of logPath
    end try
end appendEjectLog

on parseEjectRequest(requestText)
    set trimmedText to my trimText(requestText)
    set fields to my splitText(trimmedText, " ")
    if (count fields) is not 4 then return missing value
    set {protocolText, nonceText, idText, stampText} to fields
    if protocolText is not "v1" then return missing value
    if (length of nonceText) is not 32 then return missing value
    set hexChars to "0123456789abcdef"
    repeat with i from 1 to 32
        if hexChars does not contain (character i of nonceText) then return missing value
    end repeat
    set idParts to my splitText(idText, ":")
    if (count idParts) is not 2 then return missing value
    set vidText to item 1 of idParts
    set pidText to item 2 of idParts
    if (length of vidText) is not 4 or (length of pidText) is not 4 then return missing value
    repeat with i from 1 to 4
        if hexChars does not contain (character i of vidText) then return missing value
        if hexChars does not contain (character i of pidText) then return missing value
    end repeat
    set requestStamp to 0
    try
        set requestStamp to stampText as integer
    on error
        return missing value
    end try
    return {nonceText, idText, requestStamp}
end parseEjectRequest

on findPassedThroughDisk(idText)
    -- system_profiler lists no USB devices inside this VM, so find-disk.sh
    -- reads the IORegistry instead: 0 = disk name, 1 = device without media,
    -- 2 = no device with these ids.
    set idParts to my splitText(idText, ":")
    if (count idParts) is not 2 then return missing value
    set cocoa to current application
    set uniqueId to cocoa's NSUUID's UUID()'s UUIDString() as text
    set logPath to (cocoa's NSTemporaryDirectory() as text) & "reims-usb-find-" & uniqueId
    set commandText to "/bin/sh " & quoted form of (resourcesPath & "find-disk.sh") & " " & quoted form of (item 1 of idParts) & " " & quoted form of (item 2 of idParts) & " >" & quoted form of logPath & " 2>/dev/null"
    set findTask to cocoa's NSTask's launchedTaskWithLaunchPath:"/bin/sh" arguments:{"-c", commandText}
    findTask's waitUntilExit()
    set findStatus to findTask's terminationStatus() as integer
    set outputText to cocoa's NSString's stringWithContentsOfFile:logPath encoding:(cocoa's NSUTF8StringEncoding) |error|:(missing value)
    (cocoa's NSFileManager's defaultManager())'s removeItemAtPath:logPath |error|:(missing value)
    if findStatus = 2 then return "none"
    if findStatus = 1 then
        -- Attached but exposing no disk media, so there is nothing to unmount.
        return ""
    end if
    if findStatus is not 0 or outputText is missing value then return missing value
    return my normalizedDiskName(outputText as text)
end findPassedThroughDisk

on normalizedDiskName(diskText)
    -- Accept "disk4" and the volume form "disk4s2", and always return the
    -- whole disk because diskutil eject works on the parent device.
    set diskName to my trimText(diskText)
    if (length of diskName) < 5 or (length of diskName) > 14 then return missing value
    if diskName does not start with "disk" then return missing value
    set sawPartition to false
    repeat with i from 5 to (length of diskName)
        set charText to character i of diskName
        if "0123456789" does not contain charText then
            if charText is "s" and not sawPartition and i > 5 then
                set sawPartition to true
            else
                return missing value
            end if
        end if
    end repeat
    if sawPartition then
        if "0123456789" does not contain (character (length of diskName) of diskName) then return missing value
        repeat with i from 5 to (length of diskName)
            if (character i of diskName) is "s" then return text 1 thru (i - 1) of diskName
        end repeat
    end if
    return diskName
end normalizedDiskName

on startDiskUnmount(diskName, nonceText)
    set cocoa to current application
    set uniqueId to cocoa's NSUUID's UUID()'s UUIDString() as text
    set logPath to (cocoa's NSTemporaryDirectory() as text) & "reims-usb-eject-" & uniqueId
    set commandText to "umask 077; /bin/sh " & quoted form of (resourcesPath & "eject-disk.sh") & " " & quoted form of diskName & " >" & quoted form of logPath & " 2>&1"
    set ejectTask to cocoa's NSTask's launchedTaskWithLaunchPath:"/bin/sh" arguments:{"-c", commandText}
    set ejectLog to logPath
    set ejectNonce to nonceText
end startDiskUnmount

-- AppleScriptObjC cannot call the NSHomeDirectory C function (error -1708),
-- so resolve the home folder through Standard Additions instead.
on shareFolderPath()
    return (POSIX path of (path to home folder)) & "Desktop/ReimsShare/"
end shareFolderPath

on writeShareFile(fileName, payloadText)
    set cocoa to current application
    set sharePath to my shareFolderPath()
    set payloadString to cocoa's NSString's stringWithString:(payloadText as text)
    payloadString's writeToFile:(sharePath & fileName) atomically:true encoding:(cocoa's NSUTF8StringEncoding) |error|:(missing value)
end writeShareFile

on trimText(sourceText)
    set cocoa to current application
    set trimmedText to (cocoa's NSString's stringWithString:(sourceText as text))'s stringByTrimmingCharactersInSet:(cocoa's NSCharacterSet's whitespaceAndNewlineCharacterSet())
    return trimmedText as text
end trimText

on splitText(sourceText, delimiterText)
    set savedDelimiters to AppleScript's text item delimiters
    set AppleScript's text item delimiters to delimiterText
    set parts to text items of sourceText
    set AppleScript's text item delimiters to savedDelimiters
    return parts
end splitText

on showResult(titleText, resultText)
    statusLabel's setStringValue:titleText
    detailsView's setString:resultText
    detailsView's scrollRangeToVisible:(current application's NSMakeRange(0, 0))
end showResult
