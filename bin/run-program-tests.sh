#!/usr/bin/env bash

# Synopsis:
# Test bin/build-program.sh and bin/run-program.sh by building the programs in
# program-tests/ and running them with a stand-in for the caller on the other
# end of the two named pipes.

# Output:
# Outputs what differs from the expected calls, output and exit codes.

# Example:
# ./bin/run-program-tests.sh

exit_code=0
work_dir=$(mktemp -d)

# Copies a program's folder to a place the build can write to, and builds it.
# $1: program folder
build_program() {
    program_dir="${work_dir}/$(basename "$1")"
    cp -r "$1" "${program_dir}"
    bin/build-program.sh "${program_dir}" > "${work_dir}/build-stdout" 2> "${work_dir}/build-output"
    build_exit_code=$?
}

# Runs the built program, records each line it sends, and answers each one with the given reply.
# $1: reply to each call
run_program() {
    pipes_dir=$(mktemp -d -p "${work_dir}")
    mkfifo "${pipes_dir}/calls" "${pipes_dir}/replies"
    : > "${work_dir}/received"

    INTEROP_CALLS="${pipes_dir}/calls" INTEROP_REPLIES="${pipes_dir}/replies" \
        bin/run-program.sh "${program_dir}" > "${work_dir}/output" 2>&1 &
    program=$!

    # A program that never opens the pipes would leave these opens waiting, so they run in the background.
    (
        exec 3< "${pipes_dir}/calls" 4> "${pipes_dir}/replies"
        while IFS= read -r call <&3; do
            echo "${call}" >> "${work_dir}/received"
            case "${call}" in @*) continue ;; esac
            case "${call}" in
                program_started*) printf 'ok\n' >&4 ;;
                *) printf '%b\n' "$1" >&4 ;;
            esac
        done
    ) &
    caller=$!

    wait "${program}"
    program_exit_code=$?
    # The caller reads until the program's end of the pipe closes, so it has
    # every event the program sent. If it is still waiting after 2 seconds, it is stopped.
    for _ in $(seq 20); do
        kill -0 "${caller}" 2> /dev/null || break
        sleep 0.1
    done
    kill "${caller}" 2> /dev/null
    wait "${caller}" 2> /dev/null
}

check() {
    if [ "$2" != "$3" ]; then
        echo "$1: expected '$3', got '$2'"
        exit_code=1
    fi
}

echo "maze: one build, then three runs of it"
build_program program-tests/maze
check "maze: build exit code" "${build_exit_code}" 0
check "maze: build output" "$(cat "${work_dir}/build-stdout" "${work_dir}/build-output")" ""
# The runs below would fail if they built the program again.
rm "${program_dir}/main.pas"

echo "maze: comparing the calls to expected_calls.txt"
run_program 'ok\ttrue'
diff "${work_dir}/received" program-tests/maze/expected_calls.txt || exit_code=1
check "maze: exit code" "${program_exit_code}" 0
check "maze: output" "$(cat "${work_dir}/output")" ""

echo "maze: a failed call stops the program"
run_program 'error\tYou walked into a wall'
check "maze, failed call: calls" "$(tr '\n\t' ', ' < "${work_dir}/received")" "@launched tests.results_per_test tests.task_ids programs.stdout programs.stdout_per_line programs.structured_errors programs.executed_lines,program_started 0,@line_started 8,move 8,"
check "maze, failed call: exit code" "${program_exit_code}" 1

echo "maze: a done reply ends the program"
run_program 'done'
check "maze, done: calls" "$(tr '\n\t' ', ' < "${work_dir}/received")" "@launched tests.results_per_test tests.task_ids programs.stdout programs.stdout_per_line programs.structured_errors programs.executed_lines,program_started 0,@line_started 8,move 8,"
check "maze, done: exit code" "${program_exit_code}" 0

echo "prints: each print is sent with the line that printed it"
build_program program-tests/prints
check "prints: build exit code" "${build_exit_code}" 0
run_program 'ok'
diff "${work_dir}/received" program-tests/prints/expected_calls.txt || exit_code=1
check "prints: exit code" "${program_exit_code}" 0
check "prints: output" "$(cat "${work_dir}/output")" ""

echo "lines: the traced build sends each line and each change"
build_program program-tests/lines
check "lines: build exit code" "${build_exit_code}" 0
check "lines: build output" "$(cat "${work_dir}/build-stdout" "${work_dir}/build-output")" ""
run_program 'ok\ttrue'
diff "${work_dir}/received" program-tests/lines/expected_calls.txt || exit_code=1
check "lines: exit code" "${program_exit_code}" 0

echo "no-tracing: a program in a mode without exceptions runs untraced"
build_program program-tests/no-tracing
check "no-tracing: build exit code" "${build_exit_code}" 0
run_program 'ok'
check "no-tracing: calls" "$(tr '\n\t' ', ' < "${work_dir}/received")" "@launched tests.results_per_test tests.task_ids programs.stdout programs.stdout_per_line programs.structured_errors,program_started 0,move 8,"

echo "warnings: the build prints the plain program's warnings, which the traced copy hides"
build_program program-tests/warnings
check "warnings: build exit code" "${build_exit_code}" 0
check "warnings: build output" "$(cat "${work_dir}/build-stdout" "${work_dir}/build-output" | sed 's/ (50[0-9][0-9])//')" \
    "$(printf '%s\n' 'main.pas(13,12) Warning: Local variable "Unused" does not seem to be initialized' \
        'main.pas(7,10) Warning: Function result does not seem to be set')"
[ -e "${program_dir}/.worlds-trace/built" ] || {
    echo "warnings: the traced copy didn't build"
    cat "${program_dir}/.worlds-trace/errors"
    exit_code=1
}

echo "does-not-link: a program that compiles but doesn't link reports the linker's error"
build_program program-tests/does-not-link
check "does-not-link: build exit code" "${build_exit_code}" 1
grep -q -F "undefined reference to \`worlds_missing_symbol'" "${work_dir}/build-output" \
    && grep -q -F "main.pas(9,1) Error:" "${work_dir}/build-output" || {
    echo "does-not-link: the build's error output has no linker error"
    cat "${work_dir}/build-output"
    exit_code=1
}

echo "does-not-compile: the compiler's error and exit code come back from the build"
build_program program-tests/does-not-compile
check "does-not-compile: build exit code" "${build_exit_code}" 1
grep -q -F "main.pas(7,12) Error:" "${work_dir}/build-output" || {
    echo "does-not-compile: the build's error output has no compile error for line 7"
    cat "${work_dir}/build-output"
    exit_code=1
}

echo "does-not-compile: a program that wasn't built doesn't run"
run_program 'ok'
check "does-not-compile: exit code" "${program_exit_code}" 1
grep -q "Run bin/build-program.sh first" "${work_dir}/output" || {
    echo "does-not-compile: the output doesn't say that the program wasn't built"
    exit_code=1
}

echo "does-not-compile: the build sends the error as an event"
program_dir="${work_dir}/does-not-compile-events"
cp -r program-tests/does-not-compile "${program_dir}"
INTEROP_CALLS="${work_dir}/build-events" bin/build-program.sh "${program_dir}" 2> /dev/null
check "does-not-compile: build events" "$(tail -n +2 "${work_dir}/build-events")" "$(printf '@error_raised\tcompile\t7\t4001\tIncompatible types: got "Constant String" expected "LongInt"\tfile\tmain.pas\tstart_column\t12\traw\tmain.pas(7,12) Error: (4001) Incompatible types: got "Constant String" expected "LongInt"')"

echo "syntax-error: the build sends the first syntax error only"
program_dir="${work_dir}/syntax-error-events"
cp -r program-tests/syntax-error "${program_dir}"
INTEROP_CALLS="${work_dir}/build-events" bin/build-program.sh "${program_dir}" 2> /dev/null
check "syntax-error: build events" "$(tail -n +2 "${work_dir}/build-events")" "$(printf '@error_raised\tsyntax\t10\t2003\tSyntax error, ";" expected but "identifier TURNLEFT" found\tfile\tmain.pas\tstart_column\t3\traw\tmain.pas(10,3) Fatal: (2003) Syntax error, ";" expected but "identifier TURNLEFT" found')"

echo "runtime-error: an exception that nothing catches is sent with its stack"
build_program program-tests/runtime-error
check "runtime-error: build exit code" "${build_exit_code}" 0
run_program 'ok'
# On AArch64, Free Pascal 3.2.2 leaves the frame of the function that called the raising one out of the stack.
if [ "$(uname -m)" = aarch64 ]; then
    grep -v "walk$" program-tests/runtime-error/expected_calls.txt > "${work_dir}/expected"
else
    cp program-tests/runtime-error/expected_calls.txt "${work_dir}/expected"
fi
diff "${work_dir}/received" "${work_dir}/expected" || exit_code=1
check "runtime-error: exit code" "${program_exit_code}" 217
grep -q "EStuck: Too many steps: 2" "${work_dir}/output" || {
    echo "runtime-error: the crash report isn't in the error output"
    exit_code=1
}

rm -r "${work_dir}"
exit ${exit_code}
