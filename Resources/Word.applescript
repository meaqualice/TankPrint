-- Return only a document whose full path is the scratch file. Some Word versions omit
-- .docx in the displayed name; a matching basename on its own is never authority to close it.
on ownedCopy(scratchAlias, scratchPath, scratchName)
    if scratchName does not start with "TP-" or scratchName does not end with ".docx" then return missing value
    set hfsScratch to scratchAlias as text
    set shortName to text 1 thru -6 of scratchName
    tell application id "com.microsoft.Word"
        repeat with candidate in {scratchName, shortName}
            set keyName to contents of candidate
            if exists document keyName then
                set knownDoc to document keyName
                set knownPath to full name of knownDoc as text
                if knownPath is scratchPath or knownPath is hfsScratch then return knownDoc
                try
                    if (POSIX path of knownPath) is scratchPath then return knownDoc
                end try
            end if
        end repeat
    end tell
    return missing value
end ownedCopy

on run argv
    -- Never dismiss modal dialogs or quit an interactive Word session.
    if (count of argv) = 1 and (item 1 of argv) is "--temporary-items" then
        with timeout of 7 seconds
            tell application id "com.microsoft.Word" to return POSIX path of (path to temporary items from user domain)
        end timeout
    end if
    if (count of argv) = 2 and (item 1 of argv) is "--close-owned-copy" then
        if not (application id "com.microsoft.Word" is running) then return "closed"
        set scratchPath to item 2 of argv
        set scratchAlias to POSIX file scratchPath as alias
        set scratchName to name of (info for scratchAlias)
        with timeout of 2 seconds
            set owned to my ownedCopy(scratchAlias, scratchPath, scratchName)
            if owned is not missing value then
                tell application id "com.microsoft.Word" to close owned saving no
            end if
        end timeout
        return "closed"
    end if
    set sourcePath to item 1 of argv
    set srcAlias to POSIX file sourcePath as alias
    set hfsSource to srcAlias as text
    set srcName to name of (info for srcAlias)
    set checkOnly to (count of argv) = 1
    if checkOnly and not (application id "com.microsoft.Word" is running) then return "free"
    if not checkOnly then
        set workPath to item 2 of argv
        set workFile to POSIX file workPath as alias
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
                set workDoc to missing value
                repeat 15 times
                    set workDoc to my ownedCopy(workFile, workPath, workName)
                    if workDoc is not missing value then exit repeat
                    delay 0.2
                end repeat
                if workDoc is missing value then error "Word did not open the temporary copy." number -1728
                save as workDoc file name outputPath file format format PDF add to recent files false
                close workDoc saving no
            on error msg number codeNum
                try
                    set workDoc to my ownedCopy(workFile, workPath, workName)
                    if workDoc is not missing value then close workDoc saving no
                end try
                error msg number codeNum
            end try
        end tell
    end timeout
    return "converted"
end run
