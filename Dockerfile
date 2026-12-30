FROM alpine:3.24.4@sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf

# install packages required to run the tests
RUN apk add --no-cache jq coreutils bash binutils make npm
RUN apk add fpc --repository=http://dl-cdn.alpinelinux.org/alpine/edge/testing/

RUN npm install -g tap-parser

WORKDIR /opt/test-runner
COPY . .

# Every exercise ships the same two helper units in lib/, and compiling them
# took about 1 s of each run. They are compiled here once, with the flags
# used by the exercises' Makefile. bin/run.sh copies the compiled units into
# the build folder when the solution's lib/ files match these exactly.
RUN mkdir -p precompiled && \
    cp assets/lib/*.pas precompiled/ && \
    cd precompiled && \
    fpc -l- -v0 -g -gl -Sa -Cr -Sehnw FPCUnitTestUtils.pas && \
    fpc -l- -v0 -g -gl -Sa -Cr -Sehnw FPCUnitTAPReporter.pas

# bin/build-program.sh uses the rewriter to add line tracing to a copy of main.pas.
RUN mkdir /tmp/worlds-rewrite && \
    fpc -l- -v0 -FU/tmp/worlds-rewrite -obin/worlds-rewrite program/worlds_rewrite.pas && \
    rm -r /tmp/worlds-rewrite

# bin/build-program.sh links every program with the units in program/, so
# they are compiled here once, with the flags it uses.
RUN mkdir program/units && cd program && \
    for unit in worlds_*.pas; do \
        [ "${unit}" = worlds_rewrite.pas ] || fpc -l- -v0 -Mobjfpc -Sh -Sa -Cr -g -gl -FUunits "${unit}" || exit 1; \
    done
ENTRYPOINT ["/opt/test-runner/bin/run.sh"]
