FROM docker.io/library/haskell@sha256:25a2444ac7e867f11acf684ec9f7a1e3278dde9311539d6d1c165c7326733b8a
RUN apt-get update && apt-get install -y --allow-downgrades --no-install-recommends sqlite3=3.34.1-3 libsqlite3-dev=3.34.1-3 libsqlite3-0=3.34.1-3 pkg-config=0.29.2-1 libglib2.0-0=2.66.8-1+deb11u4 && rm -rf /var/lib/apt/lists/*
RUN cabal user-config init && sed -i 's|http://hackage.haskell.org|https://hackage.haskell.org|' /root/.config/cabal/config && cabal update
WORKDIR /build
COPY auditor.cabal cabal.project cabal.project.freeze ./
RUN mkdir app src test && cabal build all --only-dependencies
RUN apt-get update && apt-get install -y --no-install-recommends python3=3.9.2-3 python3.9=3.9.2-1 python3.9-minimal=3.9.2-1 libpython3.9-minimal=3.9.2-1 libpython3.9-stdlib=3.9.2-1 && rm -rf /var/lib/apt/lists/*
