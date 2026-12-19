run:
  v -cc gcc -enable-globals run VDB/main.v

fmt:
  v fmt -w VDB/

build:
  v -cc gcc -enable-globals VDB/main.v

build-oci:
  mkdir -p dist
  v -cc gcc -enable-globals -prod -cflags -static -o dist/VDB VDB/main.v

test:
  v -cc gcc test VDB/