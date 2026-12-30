#!/usr/bin/env bats

setup() {
  load ../helpers.bash
  ROOT=$(project_root)
  AWK_SCRIPT="$ROOT/lib/scale-layout.awk"
  single='{"V":2,"L":{"t":"p","w":80,"h":24,"x":0,"y":0,"a":true,"i":0,"I":"%42"}}'
  nested='{"V":2,"L":{"t":"h","w":120,"h":40,"x":0,"y":0,"c":[{"t":"p","w":60,"h":40,"x":0,"y":0,"l":0,"i":0,"I":"%0"},{"t":"v","w":59,"h":40,"x":61,"y":0,"c":[{"t":"p","w":59,"h":20,"x":61,"y":0,"a":true,"i":1,"I":"%1"},{"t":"p","w":59,"h":19,"x":61,"y":21,"i":2,"I":"%2"}]}]}}'
}

process_layout() {
  printf '%s\n' "$2" | awk -v mode="$1" -f "$AWK_SCRIPT"
}

@test "JSON v2 single panes retain their actual pane id" {
  run process_layout signature "$single"
  [ "$status" -eq 0 ]
  [ "$output" = 'LEAF:42' ]
}

@test "JSON v2 nested layouts normalize to the classic geometry" {
  run process_layout serialize "$nested"
  [ "$status" -eq 0 ]
  expected=$(checksum_layout '120x40,0,0{60x40,0,0,0,59x40,61,0[59x20,61,0,1,59x19,61,21,2]}')
  [ "$output" = "$expected" ]
}

@test "JSON v2 accepts whitespace and reordered object keys" {
  layout=' { "L" : { "I" : "%42", "y" : 0, "x" : 0, "h" : 24, "w" : 80, "i" : 0, "t" : "p" }, "V" : 2 } '
  run process_layout serialize "$layout"
  [ "$status" -eq 0 ]
  [ "$output" = "$(checksum_layout '80x24,0,0,42')" ]
}

@test "JSON v2 active and last-pane metadata do not change geometry" {
  first=$(process_layout serialize "$single")
  changed='{"V":2,"L":{"t":"p","w":80,"h":24,"x":0,"y":0,"l":4,"i":9,"I":"%42"}}'
  run process_layout serialize "$changed"
  [ "$status" -eq 0 ]
  [ "$output" = "$first" ]
}

@test "scaling accepts mixed classic and JSON v2 layouts" {
  reference='{"V":2,"L":{"t":"h","w":100,"h":30,"x":0,"y":0,"c":[{"t":"p","w":79,"h":30,"x":0,"y":0,"i":0,"I":"%0"},{"t":"p","w":20,"h":30,"x":80,"y":0,"i":1,"I":"%1"}]}}'
  current=$(checksum_layout '200x60,0,0{129x60,0,0,0,70x60,130,0,1}')
  expected=$(checksum_layout '200x60,0,0{159x60,0,0,0,40x60,160,0,1}')
  run sh -c 'printf "%s\n%s\n" "$1" "$2" | awk -v mode=scale -f "$3"' sh "$reference" "$current" "$AWK_SCRIPT"
  [ "$status" -eq 0 ]
  [ "$output" = "$expected" ]

  classic_reference=$(checksum_layout '100x30,0,0{79x30,0,0,0,20x30,80,0,1}')
  json_current='{"V":2,"L":{"t":"h","w":200,"h":60,"x":0,"y":0,"c":[{"t":"p","w":129,"h":60,"x":0,"y":0,"i":0,"I":"%0"},{"t":"p","w":70,"h":60,"x":130,"y":0,"i":1,"I":"%1"}]}}'
  run sh -c 'printf "%s\n%s\n" "$1" "$2" | awk -v mode=scale -f "$3"' sh "$classic_reference" "$json_current" "$AWK_SCRIPT"
  [ "$status" -eq 0 ]
  [ "$output" = "$expected" ]
}

@test "JSON v2 pane permutations rebind without losing the reference geometry" {
  reference=$(checksum_layout '80x24,0,0{59x24,0,0,0,20x24,60,0,1}')
  current='{"V":2,"L":{"t":"h","w":120,"h":40,"x":0,"y":0,"c":[{"t":"p","w":60,"h":40,"x":0,"y":0,"i":0,"I":"%1"},{"t":"p","w":59,"h":40,"x":61,"y":0,"i":1,"I":"%0"}]}}'
  run sh -c 'printf "%s\n%s\n" "$1" "$2" | awk -v mode=rebind -f "$3"' sh "$reference" "$current" "$AWK_SCRIPT"
  [ "$status" -eq 0 ]
  [ "$output" = "$(checksum_layout '80x24,0,0{59x24,0,0,1,20x24,60,0,0}')" ]
}

@test "JSON v2 rejects malformed or ambiguous documents without output" {
  for layout in \
    '{"V":3,"L":{"t":"p","w":80,"h":24,"x":0,"y":0,"I":"%0"}}' \
    '{"V":2,"V":2,"L":{"t":"p","w":80,"h":24,"x":0,"y":0,"I":"%0"}}' \
    '{"V":2,"L":{"t":"p","w":80,"h":24,"x":0,"y":0,"I":"%0"},}' \
    '{"V":2,"L":{"t":"p","w":80,"h":24,"x":0,"y":0,"I":"%0"}}garbage' \
    '{"V":2,"L":{"t":"p","w":80,"h":24,"x":0,"y":0,"I":"%0"}' \
    '{"V":2,"L":{"t":"p","w":80,"w":81,"h":24,"x":0,"y":0,"I":"%0"}}'
  do
    run process_layout serialize "$layout"
    [ "$status" -ne 0 ]
    [ -z "$output" ]
  done
}

@test "JSON v2 rejects invalid cells and pane identities without output" {
  for cell in \
    '{"t":"p","h":24,"x":0,"y":0,"I":"%0"}' \
    '{"t":"p","w":"80","h":24,"x":0,"y":0,"I":"%0"}' \
    '{"t":"p","w":0,"h":24,"x":0,"y":0,"I":"%0"}' \
    '{"t":"p","w":80,"h":24,"x":-1,"y":0,"I":"%0"}' \
    '{"t":"p","w":08,"h":24,"x":0,"y":0,"I":"%0"}' \
    '{"t":"p","w":8e1,"h":24,"x":0,"y":0,"I":"%0"}' \
    '{"t":"p","w":80,"h":24,"x":0,"y":0,"I":"0"}' \
    '{"t":"p","w":80,"h":24,"x":0,"y":0,"I":"%00"}' \
    '{"t":"p","w":80,"h":24,"x":0,"y":0}' \
    '{"t":"p","w":80,"h":24,"x":0,"y":0,"I":"%0","c":[]}' \
    '{"t":"p","w":80,"h":24,"x":0,"y":0,"I":"%0","a":1}' \
    '{"t":"h","w":80,"h":24,"x":0,"y":0,"c":[]}' \
    '{"t":"unknown","w":80,"h":24,"x":0,"y":0,"I":"%0"}'
  do
    run process_layout serialize "{\"V\":2,\"L\":$cell}"
    [ "$status" -ne 0 ]
    [ -z "$output" ]
  done
}

@test "JSON v2 validates pane uniqueness and split continuity" {
  for layout in \
    '{"V":2,"L":{"t":"h","w":80,"h":24,"x":0,"y":0,"c":[{"t":"p","w":40,"h":24,"x":0,"y":0,"I":"%7"},{"t":"p","w":39,"h":24,"x":41,"y":0,"I":"%7"}]}}' \
    '{"V":2,"L":{"t":"h","w":80,"h":24,"x":0,"y":0,"c":[{"t":"p","w":40,"h":24,"x":0,"y":0,"I":"%0"},{"t":"p","w":39,"h":24,"x":40,"y":0,"I":"%1"}]}}'
  do
    run process_layout serialize "$layout"
    [ "$status" -ne 0 ]
    [ -z "$output" ]
  done
}

@test "JSON v2 floating panes and unknown fields remain unsupported" {
  for cell in \
    '{"t":"p","w":80,"h":24,"x":0,"y":0,"i":0,"z":0,"I":"%0"}' \
    '{"t":"p","w":80,"h":24,"x":0,"y":0,"i":0,"future":true,"I":"%0"}'
  do
    run process_layout serialize "{\"V\":2,\"L\":$cell}"
    [ "$status" -ne 0 ]
    [ -z "$output" ]
  done
}

@test "JSON application retains pane indexes and active and last-pane metadata" {
  target=$(checksum_layout '200x60,0,0{159x60,0,0,0,40x60,160,0,1}')
  current='{"V":2,"L":{"t":"h","w":100,"h":30,"x":0,"y":0,"c":[{"t":"p","w":79,"h":30,"x":0,"y":0,"a":true,"i":1,"I":"%0"},{"t":"p","w":20,"h":30,"x":80,"y":0,"l":0,"i":0,"I":"%1"}]}}'
  run sh -c 'printf "%s\n%s\n" "$1" "$2" | awk -v mode=render -f "$3"' sh "$target" "$current" "$AWK_SCRIPT"
  [ "$status" -eq 0 ]
  [ "$output" = '{"V":2,"L":{"t":"h","w":200,"h":60,"x":0,"y":0,"c":[{"t":"p","w":159,"h":60,"x":0,"y":0,"a":true,"i":1,"I":"%0"},{"t":"p","w":40,"h":60,"x":160,"y":0,"l":0,"i":0,"I":"%1"}]}}' ]
}

@test "classic application stays classic for older tmux servers" {
  target=$(checksum_layout '80x24,0,0,42')
  current=$(checksum_layout '100x30,0,0,42')
  run sh -c 'printf "%s\n%s\n" "$1" "$2" | awk -v mode=render -f "$3"' sh "$target" "$current" "$AWK_SCRIPT"
  [ "$status" -eq 0 ]
  [ "$output" = "$target" ]
}

@test "JSON application refuses missing or duplicate pane indexes" {
  target=$(checksum_layout '80x24,0,0{40x24,0,0,0,39x24,41,0,1}')
  for current in \
    '{"V":2,"L":{"t":"h","w":80,"h":24,"x":0,"y":0,"c":[{"t":"p","w":40,"h":24,"x":0,"y":0,"I":"%0"},{"t":"p","w":39,"h":24,"x":41,"y":0,"i":0,"I":"%1"}]}}' \
    '{"V":2,"L":{"t":"h","w":80,"h":24,"x":0,"y":0,"c":[{"t":"p","w":40,"h":24,"x":0,"y":0,"i":0,"I":"%0"},{"t":"p","w":39,"h":24,"x":41,"y":0,"i":0,"I":"%1"}]}}'
  do
    run sh -c 'printf "%s\n%s\n" "$1" "$2" | awk -v mode=render -f "$3"' sh "$target" "$current" "$AWK_SCRIPT"
    [ "$status" -ne 0 ]
    [ -z "$output" ]
  done
}

# Independent fixture generator: one fixed-width left pane at each level,
# and a progressively smaller right subtree. It uses no production parser.
deep_json_layout() {
  awk -v depth="$1" 'BEGIN {
    printf "{\"V\":2,\"L\":"
    for (level = 1; level < depth; level++) {
      x = 2 * (level - 1)
      width = 2 * (depth - level) + 1
      printf "{\"t\":\"h\",\"w\":%d,\"h\":1,\"x\":%d,\"y\":0,\"c\":[", width, x
      printf "{\"t\":\"p\",\"w\":1,\"h\":1,\"x\":%d,\"y\":0,\"i\":%d,\"I\":\"%%%d\"},", x, level - 1, level - 1
    }
    printf "{\"t\":\"p\",\"w\":1,\"h\":1,\"x\":%d,\"y\":0,\"i\":%d,\"I\":\"%%%d\"}", 2 * (depth - 1), depth - 1, depth - 1
    for (level = 1; level < depth; level++)
      printf "]}"
    print "}"
  }'
}

@test "JSON nesting accepts 100 levels and rejects 101 without output" {
  run process_layout validate "$(deep_json_layout 100)"
  [ "$status" -eq 0 ]
  [ -z "$output" ]

  run process_layout validate "$(deep_json_layout 101)"
  [ "$status" -eq 2 ]
  [ -z "$output" ]
}
