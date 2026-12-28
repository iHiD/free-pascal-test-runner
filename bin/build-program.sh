#!/usr/bin/env bash

# Synopsis:
# Build the program in a folder once, so bin/run-program.sh can run it any number of times.

# Arguments:
# $1: path to the folder that holds the program, with main.pas as its entry file

# Output:
# The compiler's messages on error output, and its exit code.
# The built program is left in the folder as `program`.
# If the program doesn't compile, one @error_raised event for each error on the calls pipe.

# Example:
# ./bin/build-program.sh path/to/program/folder/

if [ -z "$1" ]; then
    echo "usage: ./bin/build-program.sh path/to/program/folder/" >&2
    exit 1
fi

if [ -n "${INTEROP_CALLS:-}" ]; then
    printf '@launched\ttests.results_per_test\ttests.task_ids\tprograms.stdout\tprograms.structured_errors\n' > "${INTEROP_CALLS}"
fi

runner_dir=$(dirname "$(dirname "$(realpath "${BASH_SOURCE[0]}")")")

cd "$1" || exit 1

# The compiled units go in their own folder, so the runner's folder can stay read-only.
mkdir -p .worlds-units || exit 1

# -v0ewq prints errors and warnings only, each with its message number, so a build that works prints nothing.
# -Mobjfpc -Sh are the mode and string type of the track's exercises, for a file with no mode of its own.
# -Sa and -Cr turn on assertions and range checks, as the exercises' Makefile does.
# -g -gl let a run-time error name the line of main.pas.
# -Fa loads program/worlds_errors.pas as if main.pas named it first in its uses clause.
# It sends an exception that nothing catches to the calls pipe.
fpc -l- -v0ewq -Mobjfpc -Sh -Sa -Cr -g -gl -Fu"${runner_dir}/program" -FU.worlds-units -Faworlds_errors -oprogram main.pas > .worlds-build-output
exit_code=$?

# The compiler prints its errors and warnings to standard output, and they go to error output here.
cat .worlds-build-output >&2

if [ "${exit_code}" -ne 0 ] && [ -n "${INTEROP_CALLS:-}" ]; then
    "${runner_dir}/bin/compile-errors.awk" .worlds-build-output >> "${INTEROP_CALLS}"
fi

exit "${exit_code}"
