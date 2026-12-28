#!/usr/bin/awk -f

# Synopsis:
# Turn Free Pascal's compile errors into @error_raised events for the calls pipe.

# Input:
# The compiler's output with -vq, which puts each message's number in brackets:
#   main.pas(9,12) Error: (4001) Incompatible types: got "Constant String" expected "LongInt"
#   main.pas(7) Fatal: (2003) Syntax error, "." expected but "end of file" found

# Output:
# One event for each error or fatal error with a file and line, up to and
# including the first syntax error, because errors after it are usually caused
# by it. The count of errors at the end is left out. Messages 2000 to 2999 come
# from the scanner, which reports syntax errors. The type is the message's number.

function escape(text) {
    gsub(/\\/, "\\\\", text)
    gsub(/\t/, "\\t", text)
    gsub(/\r/, "\\r", text)
    return text
}

done { next }

match($0, /^[^ (]+\([0-9]+(,[0-9]+)?\) (Error|Fatal): \([0-9]+\) /) {
    raw = $0
    file = substr($0, 1, index($0, "(") - 1)
    position = substr($0, index($0, "(") + 1)
    position = substr(position, 1, index(position, ")") - 1)
    split(position, parts, ",")
    line = parts[1]
    column = (2 in parts) ? parts[2] : ""
    rest = substr($0, RLENGTH + 1)
    number = substr($0, 1, RLENGTH - 2)
    sub(/.*\(/, "", number)
    # "There were 2 errors compiling module" only counts the errors above it.
    if (number == 10026)
        next
    kind = (number >= 2000 && number < 3000) ? "syntax" : "compile"

    event = "@error_raised\t" kind "\t" line "\t" number "\t" escape(rest) "\tfile\t" escape(file)
    if (column != "")
        event = event "\tstart_column\t" column
    print event "\traw\t" escape(raw)
    if (kind == "syntax")
        done = 1
}
