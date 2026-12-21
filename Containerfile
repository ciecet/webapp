# The runtime of webapp: Ruby, its gems and the programs the components
# run. The program itself is not in the image; bin/service mounts app/.
FROM docker.io/library/ruby:3.4-slim-trixie AS gems
ARG DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends build-essential
COPY Gemfile Gemfile.lock ./
RUN bundle install

FROM docker.io/library/ruby:3.4-slim-trixie
ARG DEBIAN_FRONTEND=noninteractive
# magick, convert: thumbnails and album photos; mpg123, lame: mp3
# concatenation; file: the type of a file whose name doesn't tell; curl:
# podcast feeds; socat: /chad
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
            imagemagick mpg123 lame file curl socat \
    && rm -rf /var/lib/apt/lists/*
COPY --from=gems /usr/local/bundle /usr/local/bundle
