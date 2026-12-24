-- A basename never grants ownership. These pure helpers construct a single allowed address:
-- Word's own reported Temporary Items / TP-<UUID> / TP-<same UUID>.{docx,pdf}.
on scratchStem(scratchName)
    if (length of scratchName) is 44 and scratchName ends with ".docx" then
        set jobStem to text 1 thru -6 of scratchName
    else if (length of scratchName) is 43 and scratchName ends with ".pdf" then
        set jobStem to text 1 thru -5 of scratchName
    else
        return missing value
    end if
    if (length of jobStem) is not 39 or jobStem does not start with "TP-" then return missing value
    set uuidText to text 4 thru 39 of jobStem
    repeat with i from 1 to 36
        set ch to character i of uuidText
        if i is in {9, 14, 19, 24} then
            if ch is not "-" then return missing value
        else
            if "0123456789ABCDEF" does not contain ch then return missing value
        end if
    end repeat
    return jobStem
end scratchStem

on expectedJobFile(rootPath, scratchName)
    set jobStem to my scratchStem(scratchName)
    if jobStem is missing value or rootPath does not start with "/" then return missing value
    if rootPath does not end with "/" then set rootPath to rootPath & "/"
    return rootPath & jobStem & "/" & scratchName
end expectedJobFile
-- END PURE SCRATCH ADDRESS

on isOwnedFile(scratchAlias, scratchName)
    tell application id "com.microsoft.Word" to set tempRoot to POSIX path of (path to temporary items from user domain)
    set expected to my expectedJobFile(tempRoot, scratchName)
    if expected is missing value then return false
    try
        set exactAlias to POSIX file expected as alias
        return exactAlias is scratchAlias
    on error
        return false
    end try
end isOwnedFile

on ownedCopy(scratchAlias, scratchPath, scratchName)
    set jobStem to my scratchStem(scratchName)
    if jobStem is missing value then return missing value
    if not my isOwnedFile(scratchAlias, scratchName) then return missing value
    set hfsScratch to scratchAlias as text
    tell application id "com.microsoft.Word"
        repeat with candidate in {scratchName, jobStem}
            set keyName to contents of candidate
            if exists document keyName then
                set knownDoc to document keyName
                try
                    if (posix full name of knownDoc as text) is scratchPath then return knownDoc
                end try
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

on closePair(inputAlias, inputPath, inputName)
    -- Word's Save As can rename the open document. Closing the obsolete input reference
    -- would raise -1728 *after* a successful write. Re-resolve each exact owned file.
    if inputName does not end with ".docx" or not my isOwnedFile(inputAlias, inputName) then error "Unexpected Word scratch address." number -1728
    set jobStem to my scratchStem(inputName)
    set pdfPath to (text 1 thru -6 of inputPath) & ".pdf"
    repeat with kind in {"docx", "pdf"}
        if (contents of kind) is "docx" then
            set f to inputAlias
            set p to inputPath
            set n to inputName
        else
            set f to missing value
            try
                set f to POSIX file pdfPath as alias
            end try
            set p to pdfPath
            set n to jobStem & ".pdf"
        end if
        if f is not missing value then
            set owned to my ownedCopy(f, p, n)
            if owned is not missing value then
                tell application id "com.microsoft.Word" to close owned saving no
                set remaining to my ownedCopy(f, p, n)
                if remaining is not missing value then error "Word did not close the private export copy." number -1728
            end if
        end if
    end repeat
end closePair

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
            my closePair(scratchAlias, scratchPath, scratchName)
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
            if workName does not end with ".docx" or not my isOwnedFile(workFile, workName) then error "Unexpected Word scratch input." number -1728
            if outputPath is not ((text 1 thru -6 of workPath) & ".pdf") then error "Unexpected Word scratch output." number -1728
            open workFile read only true add to recent files false
            try
                set workDoc to missing value
                repeat 15 times
                    set workDoc to my ownedCopy(workFile, workPath, workName)
                    if workDoc is not missing value then exit repeat
                    delay 0.2
                end repeat
                if workDoc is missing value then error "Word did not open the temporary copy." number -1728
                try
                    save as workDoc file name outputPath file format format PDF add to recent files false
                on error exportMessage number exportNumber
                    -- Mark only this exact stage. -1708 from opening/ownership/cleanup is a different failure.
                    if exportNumber is -1708 then error "TANKPRINT_WORD_PDF_EXPORT_UNHANDLED" number -1708
                    error exportMessage number exportNumber
                end try
                my closePair(workFile, workPath, workName)
            on error msg number codeNum
                try
                    my closePair(workFile, workPath, workName)
                end try
                error msg number codeNum
            end try
        end tell
    end timeout
    return "converted"
end run
