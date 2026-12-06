# build.sh reads the version from here
ARG HLEDGER_VERSION=2.0
ARG GHC_VERSION=9.12.4
# Snapshot for the add-ons from Hackage. Independent of HLEDGER_VERSION, so that
# hledger version bumps don't rebuild them.
ARG RESOLVER=nightly-2026-11-18

# hledger, hledger-ui, hledger-web and the scripts from hledger's bin/
# -bookworm: the binaries have to run on the bookworm-slim runtime image
FROM haskell:${GHC_VERSION}-bookworm AS dev
ARG HLEDGER_VERSION

# stack.yaml wants ghc-9.14; stack912.yaml has the same snapshot without the
# compiler override, matching the image's GHC. Also used by compile.sh.
ENV LC_ALL=C.UTF-8 \
    STACK_YAML=/build/hledger/stack912.yaml

WORKDIR /build
RUN git clone --depth 1 --branch ${HLEDGER_VERSION} https://github.com/hledgerorg/hledger && cd hledger && stack install hledger hledger-ui hledger-web
RUN cd /build/hledger/bin && ./compile.sh

# The add-ons listed in README.md. compile.sh doesn't strip them;
# the ones copied with cp are shell scripts.
RUN cd /build/hledger/bin && \
    for s in balance-as-budget balance-as-budget-multi check-postable check-tagfiles \
             combine-balances move register-max register-max2 smooth swap-dates; do \
        strip -o /root/.local/bin/hledger-$s hledger-$s || exit 1; \
    done && \
    cp hledger-bar hledger-check-buynothing hledger-dc hledger-simplebal hledger-timedothm /root/.local/bin/

# Add-ons from Hackage and git. Only /root/.stack/pantry (Hackage index and
# package sources) is cached: mounting all of /root/.stack would hide the
# base image's config.yaml (system-ghc: true).
FROM haskell:${GHC_VERSION}-bookworm AS extras
ARG RESOLVER

ENV LC_ALL=C.UTF-8

# Needs fixes for 1.42
RUN --mount=type=cache,target=/root/.stack/pantry,sharing=locked \
    stack install --resolver=$RESOLVER hledger-stockquotes-0.1.3.2

# Needs fixes for 1.41
RUN --mount=type=cache,target=/root/.stack/pantry,sharing=locked \
    stack install --resolver=$RESOLVER hledger-iadd-1.3.23

RUN --mount=type=cache,target=/root/.stack/pantry,sharing=locked \
    stack install --resolver=$RESOLVER hledger-interest-2.0.0

# Python tools, in a venv built against the same python3 as the runtime image
FROM debian:bookworm-slim AS pyvenv

RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates git python3 python3-venv && apt-get clean && rm -rf /var/lib/apt/lists

RUN python3 -m venv /usr/app/venv && /usr/app/venv/bin/pip install --no-cache-dir \
    pricehist==1.4.16 \
    git+https://gitlab.com/nobodyinperson/hledger-utils@d950b889cec3d1b73eb9cdaa30501561779f4866 \
    git+https://github.com/edkedk99/hledger-lots@a1fdd32bf996bca9cadeca7a94391bfc75aa755a

# Not needed at runtime. Keep __pycache__: the venv isn't writable by the
# hledger user, so without it every run would recompile pandas, matplotlib etc.
RUN /usr/app/venv/bin/pip uninstall -y setuptools pip && \
    find /usr/app/venv -type d -name tests -prune -exec rm -rf {} +

FROM debian:bookworm-slim

LABEL org.opencontainers.image.authors="Dmitry Astapov <dastapov@gmail.com>" \
      org.opencontainers.image.source="https://github.com/adept/hledger-docker"

RUN apt-get update && apt-get install --yes --no-install-recommends libgmp10 libtinfo6 less nano vim-tiny python3 && apt-get clean && rm -rf /var/lib/apt/lists
# One writable home for the hledger user and for any uid given with --user
# (hledger-web, matplotlib etc. write there)
RUN adduser --system --ingroup root --home /home/hledger hledger && chmod 1777 /home/hledger

COPY --from=dev /root/.local/bin/hledger* /usr/bin/
COPY --from=extras /root/.local/bin/hledger-stockquotes /root/.local/bin/hledger-iadd /root/.local/bin/hledger-interest /usr/bin/
COPY --from=pyvenv /usr/app/venv /usr/app/venv

ENV PATH="/usr/app/venv/bin:$PATH" \
    LC_ALL=C.UTF-8 \
    HOME=/home/hledger

COPY data /data
VOLUME /data

EXPOSE 5000

COPY start.sh entrypoint.sh /

# After all RUNs: a declared ARG is part of their cache keys, so version bumps
# would rebuild them
ARG HLEDGER_VERSION
LABEL org.opencontainers.image.version="${HLEDGER_VERSION}"

USER hledger
WORKDIR /data

ENTRYPOINT ["/entrypoint.sh"]
