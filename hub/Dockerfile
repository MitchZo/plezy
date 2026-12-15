# Build a small native binary, then run it on an empty image.
FROM dart:stable AS build
WORKDIR /app
# The hub has no runtime packages; skip the test package to keep the build offline-friendly.
RUN printf 'name: plezy_hub\npublish_to: none\nenvironment:\n  sdk: ^3.5.0\n' > pubspec.yaml && dart pub get --offline
COPY lib ./lib
COPY bin ./bin
RUN dart compile exe bin/server.dart -o bin/plezy-hub

FROM scratch
COPY --from=build /runtime/ /
COPY --from=build /app/bin/plezy-hub /app/plezy-hub
EXPOSE 32700
VOLUME ["/data"]
ENTRYPOINT ["/app/plezy-hub"]
