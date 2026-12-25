#!/bin/sh
# Stands in for `claude -p` in the offline tests. It keeps what it was given beside itself, and answers as Claude Code 2.1.358
# does; a word in the last message of the user says how.
dir=$(dirname "$0")
printf '%s\n' "$@" > "$dir/args"
env > "$dir/env"
ls -A > "$dir/folder"
pwd > "$dir/pwd"
while [ $# -gt 0 ]; do
  [ "$1" = --system-prompt-file ] && cp "$2" "$dir/system"
  [ "$1" = --mcp-config ] && cp "$2" "$dir/tools.tmp" && mv "$dir/tools.tmp" "$dir/tools"
  shift
done

say() { printf '%s\n' "$1"; }
event() { say "{\"type\":\"stream_event\",\"event\":$1}"; }
start() { event '{"type":"message_start","message":{"content":[]}}'; }
usage='{"input_tokens":2,"cache_creation_input_tokens":30,"cache_read_input_tokens":400,"output_tokens":9,"output_tokens_details":{"thinking_tokens":4}}'
text() { event "{\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"$1\"}}"; }
stop() { event "{\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"$1\"},\"usage\":$usage}"; event '{"type":"message_stop"}'; }
call() {
  event "{\"type\":\"content_block_start\",\"index\":$1,\"content_block\":{\"type\":\"tool_use\",\"id\":\"toolu_a$1\",\"name\":\"$2\",\"input\":{}}}"
  [ -n "$3" ] && for part in "$3" "$4"; do event "{\"type\":\"content_block_delta\",\"index\":$1,\"delta\":{\"type\":\"input_json_delta\",\"partial_json\":\"$part\"}}"; done
  event "{\"type\":\"content_block_stop\",\"index\":$1}"
}
result() { say "{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false,\"num_turns\":1,\"result\":\"$1\",\"usage\":$usage$2}"; }
# error CATEGORY STATUS TEXT
error() {
  say "{\"type\":\"assistant\",\"error\":\"$1\",\"message\":{\"content\":[]}}"
  say "{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":true,\"api_error_status\":$2,\"result\":\"$3\"$4}"
}

echo "a word on stderr, with $CLAUDE_CODE_OAUTH_TOKEN" >&2
echo "not JSON"
say '{"type":"system","subtype":"init"}'

while IFS= read -r line; do
  printf '%s\n' "$line" >> "$dir/stdin"
  case $line in
    *'"type":"assistant"'*) continue ;;
    *'"shouldQuery":false'*)
      # nothing more may come before the word that this one is taken
      early=$(timeout 0.2 head -n 1)
      [ -n "$early" ] && echo "$early" >> "$dir/early"
      say '{"type":"result","subtype":"success","is_error":false,"num_turns":0,"result":""}'
      continue
      ;;
  esac
  case $line in
    *HANG*)
      sleep 300 & echo $! > "$dir/child"
      case $line in *STUBBORN*) trap '' TERM ;; esac
      echo $$ > "$dir/pid"
      case $line in *BEGUN*) start; text Once ;; esac
      while :; do sleep 0.1; done
      ;;
    *CALLS*) start; text Looking.; call 1 mcp__t__read '{\"path\":' '\"a.txt\"}'; call 2 mcp__t__now ''; stop tool_use; sleep 300 ;;
    *STRUCTURED*) start; text aside; call 1 StructuredOutput '{\"city\":' '\"Rome\"}'; stop tool_use; result done ',"structured_output":{"city":"Rome"}' ;;
    *UNFIT*) say '{"type":"result","subtype":"error_max_structured_output_retries","is_error":true,"errors":[]}' ;;
    *LONG*) start; text cut; stop max_tokens; sleep 300 ;;
    *REFUSES*) start; text No.; stop refusal; result No. ;;
    *UNSTREAMED*) result Whole. ;;
    *BROKEN*) start; text Once; start; text Twice; result Twice ;;
    *LIMIT*)
      say "{\"type\":\"rate_limit_event\",\"rate_limit_info\":{\"status\":\"rejected\",\"resetsAt\":$(($(date +%s) + 3600))}}"
      error rate_limit 429 "You've hit your session limit · resets 3:45pm" ;;
    *UNDATED*) error rate_limit null "You've hit your weekly limit · resets Mon 12:00am" ;;
    *SIGNEDOUT*) error authentication_failed null "Not logged in, $CLAUDE_CODE_OAUTH_TOKEN" ;;
    *TOOMUCH*) error invalid_request 400 "Prompt is too long" ',"terminal_reason":"prompt_too_long"' ;;
    *OVERLOADED*) error server_error 529 "Overloaded" ;;
    *ODD*) error unknown 418 "$CLAUDE_CODE_OAUTH_TOKEN" ;;
    *EXITS*) exit 3 ;;
    *) start; text 'Hello, '; text 'you.'; stop end_turn; result 'Hello, you.' ;;
  esac
done
