FROM registry.access.redhat.com/ubi10/ubi-minimal:10.2 AS builder

ARG PLAT=x86_64
ARG RUBY_VERSION=3.4.7
ENV APP_PATH=/app
ENV LANGUAGE=en_US:en
ENV LANG=C.UTF-8
ENV LC_ALL=C.UTF-8
ENV BUNDLE_PATH=/app/vendor/bundle
ENV PLAT=$PLAT
ENV RUBY_VERSION=$RUBY_VERSION
ENV PATH="/usr/local/bin:$PATH"

WORKDIR $APP_PATH

# Install build tools and runtime libs in builder
RUN set -eux; \
    microdnf -y update; \
    microdnf -y install --setopt=install_weak_deps=0 --setopt=tsflags=nodocs \
    git gcc-c++ make which tar bzip2 \
    curl gnupg2 \
    autoconf automake patch \
    unzip zip \
    m4 \
    openssl openssl-devel \
    zlib zlib-devel \
    libyaml libyaml-devel \
    libffi libffi-devel \
    ncurses ncurses-devel \
    findutils diffutils procps-ng \
    ca-certificates \
    libpq libpq-devel \
    krb5-libs \
    openldap \
    cyrus-sasl-lib \
    keyutils-libs \
    libevent \
    lz4-libs \
    tzdata \
    sqlite sqlite-devel \
    libxml2 libxml2-devel \
    libxslt libxslt-devel \
    pkgconf-pkg-config \
    && microdnf clean all

# Install PostgreSQL 17 client from PGDG
RUN set -eux; \
    curl -fsSL https://download.postgresql.org/pub/repos/yum/reporpms/EL-10-x86_64/pgdg-redhat-repo-latest.noarch.rpm -o /tmp/pgdg.rpm; \
    rpm -Uvh /tmp/pgdg.rpm; \
    mkdir -p /etc/dnf/vars; \
    echo "10" > /etc/dnf/vars/releasever_major; \
    echo "2" > /etc/dnf/vars/releasever_minor; \
    microdnf -y install \
    --setopt=install_weak_deps=0 \
    --setopt=tsflags=nodocs \
    postgresql17; \
    ln -sf /usr/pgsql-17/bin/psql /usr/bin/psql; \
    ln -sf /usr/pgsql-17/bin/pg_dump /usr/bin/pg_dump; \
    ln -sf /usr/pgsql-17/bin/pg_restore /usr/bin/pg_restore; \
    microdnf clean all; \
    rm -f /tmp/pgdg.rpm

# Install local RPMs shipped in repo (EL10 builds)
COPY rpms/ /tmp/rpms/
RUN if ls /tmp/rpms/*.rpm >/dev/null 2>&1; then rpm -Uvh --nosignature /tmp/rpms/*.rpm; fi

# Build and install Ruby from source (no RVM)
RUN set -eux; \
    curl -fsSL https://cache.ruby-lang.org/pub/ruby/${RUBY_VERSION%.*}/ruby-${RUBY_VERSION}.tar.gz -o /tmp/ruby.tar.gz; \
    mkdir -p /tmp/ruby-src; tar -xzf /tmp/ruby.tar.gz -C /tmp/ruby-src --strip-components=1; \
    cd /tmp/ruby-src; \
    ./configure --disable-install-doc --with-openssl-dir=/usr; \
    make -j"$(nproc)" && make install; \
    rm -rf /tmp/ruby-src /tmp/ruby.tar.gz

COPY Gemfile Gemfile.lock .ruby-version $APP_PATH/

# Install gems from the resolved lockfile at BUNDLE_PATH.
RUN mkdir -p /app/vendor/bundle

# Install the EXACT bundler version from Gemfile.lock ("BUNDLED WITH")
RUN set -eux; \
    gem install bundler -v 2.7.2 --no-document; \
    bundle config set without 'development test'; \
    bundle install --verbose; \
    bundle config set deployment true

# Copy application sources
COPY app/       $APP_PATH/app
COPY bin/       $APP_PATH/bin
COPY config/    $APP_PATH/config
COPY db/        $APP_PATH/db
COPY fixtures/  $APP_PATH/fixtures
COPY lib/       $APP_PATH/lib
COPY log/       $APP_PATH/log
COPY public/    $APP_PATH/public
COPY config.ru  $APP_PATH/
COPY Rakefile   $APP_PATH/
COPY README.md  $APP_PATH/README.md

# Ensure rackup and sidekiq binstubs match the installed bundle and are executable
RUN set -eux; \
    bundle binstub rackup sidekiq --force; \
    chmod +x $APP_PATH/bin/*

COPY docker-entrypoint.sh /tmp/docker-entrypoint.sh

# Collect runtime artifacts to a staging dir
RUN mkdir -p /runtime/usr/local /runtime/etc /runtime/usr/bin /runtime/usr/lib64 && \
    mkdir -p /runtime/usr/local/bin /runtime/usr/local/lib && \
    cp -a /usr/local/bin/ruby /runtime/usr/local/bin/ && \
    cp -a /usr/local/bin/gem /runtime/usr/local/bin/ 2>/dev/null || true && \
    cp -a /usr/local/bin/rake /runtime/usr/local/bin/ 2>/dev/null || true && \
    cp -a /usr/local/bin/bundle /runtime/usr/local/bin/ 2>/dev/null || true && \
    cp -a /usr/local/bin/bundler /runtime/usr/local/bin/ 2>/dev/null || true && \
    cp -a /usr/local/lib/ruby /runtime/usr/local/lib/ && \
    cp -a /etc/pki /runtime/etc/ && \
    cp -a /etc/ssl /runtime/etc/ || true && \
    mkdir -p /runtime/etc/crypto-policies/back-ends && \
    if [ -f /etc/crypto-policies/back-ends/opensslcnf.config ]; then \
        cp -a /etc/crypto-policies/back-ends/opensslcnf.config /runtime/etc/crypto-policies/back-ends/; \
    elif [ -f /usr/share/crypto-policies/back-ends/opensslcnf.config ]; then \
        cp -a /usr/share/crypto-policies/back-ends/opensslcnf.config /runtime/etc/crypto-policies/back-ends/; \
    fi && \
    cp -a /usr/bin/openssl /runtime/usr/bin/ && \
    for b in \
        /usr/bin/psql /usr/bin/pg_dump /usr/bin/pg_restore \
        /usr/pgsql-17/bin/psql /usr/pgsql-17/bin/pg_dump /usr/pgsql-17/bin/pg_restore; do \
        [ -f "$b" ] || continue; \
        cp -aL "$b" /runtime/usr/bin/ 2>/dev/null || true; \
    done && \
    mkdir -p /runtime/usr/lib64/ossl-modules && \
    cp -a /usr/lib64/ossl-modules/* /runtime/usr/lib64/ossl-modules/ 2>/dev/null || true

# Provide a minimal OpenSSL config that doesn't rely on system crypto policies
COPY openssl.cnf /runtime/etc/ssl/openssl.cnf
COPY openssl.cnf /runtime/etc/pki/tls/openssl.cnf

# Auto-collect shared library dependencies for Ruby, native gems, and psql
RUN set -eux; \
    mkdir -p /runtime/usr/lib64; \
    targets="/usr/local/bin/ruby /usr/bin/psql /usr/bin/pg_dump /usr/bin/pg_restore /usr/bin/git /usr/bin/zip /usr/bin/unzip /usr/bin/find"; \
    if [ -d "$APP_PATH/vendor/bundle" ]; then \
        sofiles=$(find "$APP_PATH/vendor/bundle" -type f -name "*.so" || true); \
        targets="$targets $sofiles"; \
    fi; \
    for t in $targets; do \
        [ -f "$t" ] || continue; \
        ldd "$t" | awk '/=> \/|\//{print $3}' | sed -e 's/(0x[0-9a-fA-F]\+)//g' | grep -E '^/' || true; \
    done | sort -u | while read -r lib; do \
        [ -f "$lib" ] || continue; \
        cp -aL "$lib" /runtime/usr/lib64/ 2>/dev/null || true; \
    done

RUN set -eux; \
    # Copy commonly required runtime shared libraries (dereferencing versioned GCC/C++ symlinks)
    cp -aL /usr/lib64/libgcc_s*            /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -aL /lib64/libgcc_s*                /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -aL /usr/lib64/libstdc++.so*        /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -aL /lib64/libstdc++.so*            /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libcurl.so.*          /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libnghttp2.so.*       /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libidn2.so.*          /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libpsl.so.*           /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libssh2.so.*          /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libunistring.so.*     /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libnettle.so.*        /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libhogweed.so.*       /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libgnutls.so.*        /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libgmp.so.*           /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libbrotlidec.so.*     /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libbrotlicommon.so.*  /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libzstd.so.*          /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libnss3.so.*          /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libnssutil3.so.*      /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libsmime3.so.*        /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libplc4.so.*          /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libplds4.so.*         /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libnspr4.so.*         /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libpq.so.*            /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libssl.so.*           /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libcrypto.so.*        /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libcrypt.so.*         /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /lib64/libcrypt.so.*             /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libgssapi_krb5.so.*   /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libkrb5.so.*          /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libkrb5support.so.*   /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libk5crypto.so.*      /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libcom_err.so.*       /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libldap.so.*          /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/liblber.so.*          /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libsasl2.so.*         /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /lib64/libgssapi_krb5.so.*       /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /lib64/libkrb5.so.*              /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /lib64/libkrb5support.so.*       /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /lib64/libk5crypto.so.*          /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /lib64/libcom_err.so.*           /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /lib64/libldap*.so.*             /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /lib64/liblber.so.*              /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /lib64/libsasl2.so.*             /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libkeyutils.so.*      /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /lib64/libkeyutils.so.*          /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libevent-*.so*        /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /lib64/libevent-*.so*            /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/liblz4.so.*           /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /lib64/liblz4.so.*               /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libyaml-0.so.*        /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libreadline.so.*      /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libncursesw.so.*      /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libbz2.so.*           /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /lib64/libbz2.so.*               /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libz.so.*             /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libzstd.so.*          /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libgmp.so.*           /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libffi.so.*           /runtime/usr/lib64/ 2>/dev/null || true; \
    cp -a /usr/lib64/libgdbm.so.*          /runtime/usr/lib64/ 2>/dev/null || true; \
    # App and runtime home directories
    cp -a $APP_PATH /runtime/app; \
    mkdir -p /runtime/app/tmp/pids /runtime/app/log /runtime/home/registry; \
    # Zip/unzip utilities required by certain jobs
    if [ -x /usr/bin/zip ]; then cp -a /usr/bin/zip /runtime/usr/bin/zip; fi; \
    if [ -x /usr/bin/unzip ]; then cp -a /usr/bin/unzip /runtime/usr/bin/unzip; fi; \
    # find command for scripts that rely on findutils
    if [ -x /usr/bin/find ]; then cp -a /usr/bin/find /runtime/usr/bin/find; fi; \
    # Timezone data for TZInfo
    mkdir -p /runtime/usr/share && cp -a /usr/share/zoneinfo /runtime/usr/share/zoneinfo; \
    chmod 0755 /tmp/docker-entrypoint.sh; \
    cp /tmp/docker-entrypoint.sh /runtime/usr/bin/docker-entrypoint.sh; \
    chown -R 1000:1000 /runtime/app /runtime/home/registry

# Test target: build explicitly with `docker build --target test` or
# `docker compose -f docker-compose.test.yml build`
FROM builder AS test
ENV RACK_ENV=test \
    BUNDLE_PATH=/app/vendor/bundle \
    BUNDLE_WITHOUT="" \
    BUNDLE_DEPLOYMENT=false
RUN set -eux; \
    bundle config unset without; \
    bundle config unset deployment; \
    bundle install --jobs 4 --retry 3; \
    bundle check
COPY spec/ /app/spec/
COPY .rspec /app/.rspec
CMD ["bundle", "exec", "rspec"]

# Production Runtime stage (UBI 10.2 micro — matches builder ABI)
FROM registry.access.redhat.com/ubi10/ubi-micro:10.2 AS runtime

ENV APP_PATH=/app
ARG RUBY_VERSION=3.4.7
ENV PATH="/app/bin:/usr/local/bin:$PATH"
ENV LD_LIBRARY_PATH="/usr/lib64:/lib64:/usr/local/lib"
ENV OPENSSL_MODULES="/usr/lib64/ossl-modules"
ENV OPENSSL_CONF="/etc/pki/tls/openssl.cnf"
ENV HOME="/home/registry"
ENV BUNDLE_PATH="/app/vendor/bundle"
ENV BUNDLE_GEMFILE="/app/Gemfile"
ENV BUNDLE_DEPLOYMENT="true"
ENV BUNDLE_WITHOUT="development:test"

WORKDIR $APP_PATH

# Copy runtime files from builder with non-root ownership on /app
COPY --from=builder /runtime/ /

# Configure non-root user 1000:1000 cleanly (ubi-micro lacks useradd)
RUN set -eux; \
    uid=1000; gid=1000; \
    mkdir -p /home/registry /app/tmp/pids /app/log; \
    grep -q "^registry:" /etc/group || echo "registry:x:${gid}:" >> /etc/group; \
    grep -q "^registry:" /etc/passwd || echo "registry:x:${uid}:${gid}:Registry User:/home/registry:/bin/sh" >> /etc/passwd; \
    chown -R ${uid}:${gid} /app /home/registry; \
    chmod 0755 /usr/bin/docker-entrypoint.sh

# Numeric UID:GID satisfies Kubernetes `runAsNonRoot: true` without needing a UID lookup
USER 1000:1000

ENTRYPOINT ["/usr/bin/docker-entrypoint.sh"]
CMD ["bundle", "exec", "rackup", "-o", "0.0.0.0", "-p", "9292"]

EXPOSE 9292