#!/usr/bin/env bash

# Synopsis:
# Build the program in a folder once, so bin/run-program.sh can run it any number of times.

# Arguments:
# $1: path to the folder that holds the program, with main.pas as its entry file

# Output:
# The compiler's messages on error output, and its exit code.
# The built program is left in the folder as `program`. If a traced copy of
# main.pas builds, `program` is the traced build, which sends @line_started and
# @variable_changed events (see program/worlds_rewrite.pas and program/worlds_trace.pas).

# Example:
# ./bin/build-program.sh path/to/program/folder/

if [ -z "$1" ]; then
    echo "usage: ./bin/build-program.sh path/to/program/folder/" >&2
    exit 1
fi

if [ -n "${INTEROP_CALLS:-}" ]; then
    printf '@launched\ttests.results_per_test\ttests.task_ids\tprograms.stdout\tprograms.executed_lines\n' > "${INTEROP_CALLS}"
fi

runner_dir=$(dirname "$(dirname "$(realpath "${BASH_SOURCE[0]}")")")

cd "$1" || exit 1

# The compiled units go in their own folder, so the runner's folder can stay read-only.
mkdir -p .worlds-units || exit 1

# -v0ew prints errors and warnings only, so a build that works prints nothing.
# -Mobjfpc -Sh are the mode and string type of the track's exercises, for a file with no mode of its own.
# -Sa and -Cr turn on assertions and range checks, as the exercises' Makefile does.
# -g -gl let a run-time error name the line of main.pas.
# The image compiles the units in program/ into program/units, so a build
# compiles only the program's own units. A checkout used outside the image
# compiles them from program/ into .worlds-units.
flags=(-l- -v0ew -Mobjfpc -Sh -Sa -Cr -g -gl)
units=(-Fu"${runner_dir}/program")
[ -d "${runner_dir}/program/units" ] && units=(-Fu"${runner_dir}/program/units" "${units[@]}")

# The plain program is compiled first, without linking it, so the compiler's
# errors and warnings describe the student's own code. The traced copy can
# hide a warning, such as a local variable that is never set, because the
# tracer reads every variable. Linking takes most of a build's time, so the
# plain program is only linked if the traced copy doesn't build.
# The compiler prints its errors and warnings to standard output, and they go to error output here.
fpc "${flags[@]}" "${units[@]}" -FU.worlds-units -Cn -o.worlds-units/program main.pas > .worlds-units/check-output
exit_code=$?
cat .worlds-units/check-output >&2
[ "${exit_code}" -ne 0 ] && exit "${exit_code}"

# The rewriter is built at image build. A checkout used outside the image
# builds it the first time it is needed.
rewrite="${runner_dir}/bin/worlds-rewrite"
if [ ! -x "${rewrite}" ]; then
    rewrite_units=$(mktemp -d)
    fpc -l- -v0 -FU"${rewrite_units}" -o"${rewrite}" "${runner_dir}/program/worlds_rewrite.pas" > /dev/null 2>&1
    rm -r "${rewrite_units}"
fi

# Build a copy of main.pas with calls to the line tracer added, in its own
# folder, so its debug information names main.pas. -Fa loads the tracer as if
# the copy named it first in its uses clause. Its compile errors stay out of the
# output, because they could describe the added calls. If the copy doesn't
# build, a copy that traces lines without variables is tried, and then the
# plain program is kept, and bin/run-program.sh doesn't announce executed lines.
trace_dir=.worlds-trace
rm -rf "${trace_dir}"
mkdir "${trace_dir}" || exit 1
for variables in "" --no-variables; do
    # shellcheck disable=SC2086
    if "${rewrite}" ${variables} main.pas "${trace_dir}/main.pas" 2>> "${trace_dir}/errors" \
        && (cd "${trace_dir}" && fpc "${flags[@]}" -Fu.. "${units[@]}" -FU../.worlds-units \
            -Faworlds_trace -oprogram main.pas >> errors 2>&1); then
        mv "${trace_dir}/program" program
        touch "${trace_dir}/built"
        exit 0
    fi
done

# The check above has already printed the compiler's messages, so only those
# that linking adds are printed here.
fpc "${flags[@]}" "${units[@]}" -FU.worlds-units -oprogram main.pas > .worlds-units/link-output
exit_code=$?
[ "${exit_code}" -ne 0 ] && awk 'FILENAME == ARGV[1] { printed[$0] = 1; next } !printed[$0]' \
    .worlds-units/check-output .worlds-units/link-output >&2
exit "${exit_code}"
