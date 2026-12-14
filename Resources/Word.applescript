on run argv
    set sourcePath to item 1 of argv
    set srcAlias to POSIX file sourcePath as alias
    set hfsSource to srcAlias as text
    set srcName to name of (info for srcAlias)
    set checkOnly to (count of argv) = 1
    if checkOnly and not (application id "com.microsoft.Word" is running) then return "free"
    if not checkOnly then
        set workFile to POSIX file (item 2 of argv) as alias
        set outputPath to item 3 of argv
        set workName to item 4 of argv
    end if
    with timeout of 90 seconds
        tell application id "com.microsoft.Word"
            if exists document srcName then
                set docPath to full name of document srcName as text
                if docPath is hfsSource or docPath is sourcePath then return "busy"
                try
                    if (POSIX path of docPath) is sourcePath then return "busy"
                end try
                if docPath starts with "https:" then return "busy"
            end if
            if checkOnly then return "free"
            open workFile read only true add to recent files false
            try
                set workDoc to document workName
                save as workDoc file name outputPath file format format PDF add to recent files false
                close workDoc saving no
            on error msg number codeNum
                try
                    close document workName saving no
                end try
                error msg number codeNum
            end try
        end tell
    end timeout
    return "converted"
end run
