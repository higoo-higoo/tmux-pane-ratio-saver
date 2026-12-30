#!/usr/bin/env bats

setup() {
  load ../helpers.bash
  ROOT=$(project_root)
  start_tmux 180 60
}

teardown() {
  stop_tmux
}

@test "three-pane ratios are restored from the server layout format" {
  tmux_test split-window -h -l 80%
  tmux_test split-window -h -l 25%
  load_plugin
  reference=$(window_option @0 @pane-ratio-saver-reference-layout)

  tmux_test resize-window -t @0 -x 300 -y 60
  wait_until state_is_settled @0 300x60
  [ "$(tmux_test list-panes -t @0 -F '#{pane_width}')" = $'59\n179\n60' ]
  [ "$(window_option @0 @pane-ratio-saver-reference-layout)" = "$reference" ]
}

@test "changing the active pane does not replace the original reference" {
  tmux_test split-window -h -l 25%
  load_plugin
  reference=$(window_option @0 @pane-ratio-saver-reference-layout)
  tmux_test resize-window -t @0 -x 300 -y 60
  wait_until state_is_settled @0 300x60

  tmux_test select-pane -t %0
  tmux_test run-shell "'$ROOT/scripts/dispatch.sh' layout '@0'"
  [ "$(window_option @0 @pane-ratio-saver-reference-layout)" = "$reference" ]
  tmux_test resize-window -t @0 -x 180 -y 60
  wait_until state_is_settled @0 180x60
  [ "$(window_layout @0)" = "$reference" ]
}

@test "new sessions initialize their first window without a window payload" {
  load_plugin
  # Exercise session-created itself rather than being rescued by window-linked.
  tmux_test set-hook -gu 'window-linked[9871]'
  tmux_test new-session -d -s secondary -x 100 -y 35
  wait_until option_equals @1 @pane-ratio-saver-state-version 1
  [ -n "$(window_option @1 @pane-ratio-saver-reference-layout)" ]
}

@test "detached new-window command hooks resolve their own window context" {
  load_plugin
  tmux_test set-hook -gu 'window-linked[9871]'
  tmux_test new-window -d -t primary:
  wait_until option_equals @1 @pane-ratio-saver-state-version 1
}

@test "JSON resize preserves panes whose index order differs from geometric order" {
  raw=$(tmux_test display-message -p -t @0 '#{window_layout}')
  case $raw in '{'*) ;; *) skip 'requires JSON layout application' ;; esac
  tmux_test split-window -h -l 25%
  layout='{"V":2,"L":{"t":"h","w":180,"h":60,"x":0,"y":0,"c":[{"t":"p","w":134,"h":60,"x":0,"y":0,"a":true,"i":1,"I":"%1"},{"t":"p","w":45,"h":60,"x":135,"y":0,"i":0,"I":"%0"}]}}'
  tmux_test select-layout -t @0 "$layout" >/dev/null
  load_plugin
  reference=$(window_option @0 @pane-ratio-saver-reference-layout)

  tmux_test resize-window -t @0 -x 300 -y 90
  wait_until state_is_settled @0 300x90
  [ "$(tmux_test display-message -p -t %1 '#{pane_left}|#{pane_width}|#{pane_index}|#{pane_active}')" = '0|224|1|1' ]
  [ "$(tmux_test display-message -p -t %0 '#{pane_left}|#{pane_width}|#{pane_index}')" = '225|75|0' ]
  [ "$(window_option @0 @pane-ratio-saver-reference-layout)" = "$reference" ]
}

@test "nested split ratios survive simultaneous width and height changes" {
  tmux_test split-window -h -l 25%
  tmux_test split-window -v -l 25%
  load_plugin
  reference=$(window_option @0 @pane-ratio-saver-reference-layout)

  tmux_test resize-window -t @0 -x 300 -y 90
  wait_until state_is_settled @0 300x90
  [ "$(tmux_test list-panes -t @0 -F '#{pane_width}|#{pane_height}|#{pane_left}|#{pane_top}')" = \
    $'224|90|0|0\n75|66|225|0\n75|23|225|67' ]
  [ "$(window_option @0 @pane-ratio-saver-reference-layout)" = "$reference" ]
}

@test "pane indexes and last-pane history survive repeated resizes" {
  tmux_test set-option -w -t @0 pane-base-index 5
  tmux_test split-window -h -l 25%
  tmux_test split-window -v -l 25%
  tmux_test select-pane -t %0
  tmux_test select-pane -t %2
  tmux_test select-pane -t %1
  load_plugin
  reference=$(window_option @0 @pane-ratio-saver-reference-layout)

  for size in 300x90 240x80 180x60; do
    tmux_test resize-window -t @0 -x "${size%x*}" -y "${size#*x}"
    wait_until state_is_settled @0 "$size"
    [ "$(tmux_test display-message -p -t @0 '#{pane_id}|#{pane_index}')" = '%1|6' ]
    [ "$(window_option @0 @pane-ratio-saver-reference-layout)" = "$reference" ]
  done
  tmux_test last-pane -t @0
  [ "$(tmux_test display-message -p -t @0 '#{pane_id}|#{pane_index}')" = '%2|7' ]
}

@test "JSON floating layouts leave both geometry and saved state alone" {
  raw=$(tmux_test display-message -p -t @0 '#{window_layout}')
  case $raw in '{'*) ;; *) skip 'requires JSON layout output and floating panes' ;; esac
  tmux_test split-window -h -l 25%
  load_plugin
  reference=$(window_option @0 @pane-ratio-saver-reference-layout)
  last_size=$(window_option @0 @pane-ratio-saver-last-size)
  floating=$(tmux_test new-pane -dP -t @0 -x 20 -y 10 -X 4 -Y 3 -F '#{pane_id}' 'sleep 300')
  tmux_test resize-window -t @0 -x 300 -y 90
  raw=$(tmux_test display-message -p -t @0 '#{window_layout}')

  tmux_test run-shell "'$ROOT/scripts/dispatch.sh' resize '@0'"
  [ "$(tmux_test display-message -p -t @0 '#{window_layout}')" = "$raw" ]
  [ "$(window_option @0 @pane-ratio-saver-reference-layout)" = "$reference" ]
  [ "$(window_option @0 @pane-ratio-saver-last-size)" = "$last_size" ]
  [ "$(tmux_test display-message -p -t "$floating" '#{pane_floating_flag}')" = 1 ]
}
