run:
  v -cc gcc run VDB/main.v

fmt:
  v fmt -w VDB/

build:
  v -cc gcc VDB/main.v

build-oci:
  mkdir -p dist
  v -cc gcc -prod -cflags -static -o dist/VDB VDB/main.v

test:
  v -cc gcc test VDB/