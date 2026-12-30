# Parse, validate, inspect, and serialize tmux's tiled layout formats.
#
# Usage:
#   awk -v mode=validate  -f scale-layout.awk  # one layout on stdin
#   awk -v mode=signature -f scale-layout.awk  # one layout on stdin
#   awk -v mode=shape     -f scale-layout.awk  # one layout on stdin
#   awk -v mode=serialize -f scale-layout.awk  # one layout on stdin
#   awk -v mode=scale     -f scale-layout.awk  # reference and current layouts
#   awk -v mode=rebind    -f scale-layout.awk  # preserve geometry, copy pane order
#   awk -v mode=render    -f scale-layout.awk  # target geometry and current metadata

BEGIN {
    comma = ","
    next_node = 0
}

{
    input[NR] = $0
}

END {
    if (mode == "")
        mode = "validate"

    if (mode == "validate" || mode == "signature" || mode == "shape" || mode == "serialize") {
        if (NR != 1) {
            report("expected exactly one layout")
            exit 2
        }

        root = parse_layout(input[1], 1)
        if (!root) {
            report(parse_error)
            exit 2
        }

        if (mode == "signature")
            print topology(root)
        else if (mode == "shape")
            print structure(root)
        else if (mode == "serialize") {
            body = serialize(root)
            print checksum(body) "," body
        }
        exit 0
    }

    if (mode == "render") {
        if (NR != 2) {
            report("expected target geometry and current layout")
            exit 2
        }
        target_root = parse_layout(input[1], 1)
        if (!target_root) {
            report("invalid target: " parse_error)
            exit 2
        }
        current_root = parse_layout(input[2], 2)
        if (!current_root) {
            report("invalid current layout: " parse_error)
            exit 2
        }
        if (topology(target_root) != topology(current_root)) {
            report("layout topology differs")
            exit 3
        }
        if (input[2] ~ /^[[:space:]]*\{/) {
            if (!validate_json_metadata(current_root, 2)) {
                report(parse_error)
                exit 2
            }
            print "{\"V\":2,\"L\":" serialize_json(target_root, 2) "}"
        } else {
            body = serialize(target_root)
            print checksum(body) comma body
        }
        exit 0
    }

    if (mode == "rebind") {
        if (NR != 2) {
            report("expected reference and current layouts")
            exit 2
        }

        reference_root = parse_layout(input[1], 1)
        if (!reference_root) {
            report("invalid reference: " parse_error)
            exit 2
        }
        current_root = parse_layout(input[2], 2)
        if (!current_root) {
            report("invalid current layout: " parse_error)
            exit 2
        }
        if (structure(reference_root) != structure(current_root) ||
            !same_pane_set(reference_root, current_root)) {
            report("layout structure or pane set differs")
            exit 3
        }

        copy_pane_order(reference_root, current_root)
        body = serialize(reference_root)
        print checksum(body) comma body
        exit 0
    }

    if (mode == "scale") {
        if (NR != 2) {
            report("expected reference and current layouts")
            exit 2
        }

        reference_root = parse_layout(input[1], 1)
        if (!reference_root) {
            report("invalid reference: " parse_error)
            exit 2
        }
        current_root = parse_layout(input[2], 2)
        if (!current_root) {
            report("invalid current layout: " parse_error)
            exit 2
        }
        if (topology(reference_root) != topology(current_root)) {
            report("layout topology differs")
            exit 3
        }

        calculate_minimum(reference_root)
        scaled_width = (target_width == "" ? node_width[current_root] : target_width + 0)
        scaled_height = (target_height == "" ? node_height[current_root] : target_height + 0)
        if (scaled_width < 1 || scaled_height < 1 ||
            !scale_node(reference_root, scaled_width, scaled_height,
                        node_x[current_root], node_y[current_root])) {
            report("target is smaller than the layout minimum")
            exit 4
        }

        body = serialize(reference_root)
        print checksum(body) comma body
        exit 0
    }

    report("unknown mode: " mode)
    exit 2
}

function report(message) {
    if (debug)
        print "scale-layout.awk: " message > "/dev/stderr"
}

function fail(message) {
    if (parse_error == "")
        parse_error = message " at byte " cursor
    return 0
}

function is_hex(value,    i, c) {
    if (length(value) != 4)
        return 0
    for (i = 1; i <= 4; i++) {
        c = substr(value, i, 1)
        if (index("0123456789abcdefABCDEF", c) == 0)
            return 0
    }
    return 1
}

function parse_layout(layout, tree_id,    separator, supplied, body, root) {
    parse_error = ""
    if (layout ~ /^[[:space:]]*\{/)
        return parse_json_layout(layout, tree_id)

    separator = index(layout, comma)
    if (!separator)
        return fail("missing checksum separator")

    supplied = substr(layout, 1, separator - 1)
    body = substr(layout, separator + 1)
    if (!is_hex(supplied))
        return fail("invalid checksum field")
    if (body == "")
        return fail("empty layout body")
    if (tolower(supplied) != checksum(body))
        return fail("checksum mismatch")

    source = body
    source_length = length(source)
    cursor = 1
    current_tree = tree_id
    root = parse_cell()
    if (!root)
        return 0
    if (cursor <= source_length)
        return fail("trailing input")
    if (!validate_node(root, tree_id))
        return 0
    return root
}

# tmux emits a small JSON schema, not arbitrary JSON values. Parse its known
# fields strictly and reject floating panes (z) or future extensions rather
# than dropping information before a layout is normalized or applied.
function parse_json_layout(layout, tree_id,    root) {
    source = layout
    source_length = length(source)
    cursor = 1
    current_tree = tree_id
    root = parse_json_object("document", 0)
    if (!root)
        return 0
    json_whitespace()
    if (cursor <= source_length)
        return fail("trailing JSON input")
    if (!validate_node(root, tree_id))
        return 0
    return root
}

function json_whitespace() {
    while (cursor <= source_length && substr(source, cursor, 1) ~ /[ \t\r\n]/)
        cursor++
}

function json_expect(character) {
    json_whitespace()
    return expect(character, character " in JSON layout")
}

function json_string(    start, c) {
    if (!json_expect("\""))
        return 0
    start = cursor
    while (cursor <= source_length) {
        c = substr(source, cursor++, 1)
        if (c == "\"") {
            json_text = substr(source, start, cursor - start - 1)
            return 1
        }
        # Layout keys, cell types, and %pane IDs never contain escapes.
        if (c == "\\" || c ~ /[[:cntrl:]]/)
            return fail("unsupported JSON string")
    }
    return fail("unterminated JSON string")
}

function json_uint(field,    start, value) {
    json_whitespace()
    start = cursor
    value = parse_uint(0, field)
    if (value < 0)
        return -1
    if ((cursor - start > 1 && substr(source, start, 1) == "0") || value > 4294967295) {
        fail("invalid JSON integer")
        return -1
    }
    return value
}

function parse_json_object(kind, depth,    node, key, value, token, child, count, type, pane) {
    if (depth > 100)
        return fail("JSON layout nesting is too deep")
    if (!json_expect("{"))
        return 0
    node = ++next_node
    while (1) {
        if (!json_string())
            return 0
        key = json_text
        if ((node, key) in json_field)
            return fail("duplicate JSON field " key)
        if ((kind == "document" && key !~ /^(V|L)$/) ||
            (kind == "cell" && key !~ /^(t|w|h|x|y|c|I|i|a|l)$/))
            return fail("unsupported JSON field " key)
        if (!json_expect(":"))
            return 0

        if (key == "L") {
            value = parse_json_object("cell", depth + 1)
            if (!value)
                return 0
        } else if (key == "c") {
            if (!json_expect("["))
                return 0
            count = 0
            while (1) {
                child = parse_json_object("cell", depth + 1)
                if (!child)
                    return 0
                node_child[node, ++count] = child
                json_whitespace()
                token = substr(source, cursor++, 1)
                if (token == "]")
                    break
                if (token != comma)
                    return fail("expected JSON child separator")
            }
            value = node_count[node] = count
        } else if (key == "t" || key == "I") {
            if (!json_string())
                return 0
            value = json_text
        } else if (key == "a") {
            json_whitespace()
            if (substr(source, cursor, 4) == "true") {
                value = 1
                cursor += 4
            } else if (substr(source, cursor, 5) == "false") {
                value = 0
                cursor += 5
            } else
                return fail("expected JSON boolean")
        } else {
            value = json_uint(key)
            if (value < 0)
                return 0
        }
        json_field[node, key] = value
        json_whitespace()
        token = substr(source, cursor++, 1)
        if (token == "}")
            break
        if (token != comma)
            return fail("expected JSON field separator")
    }

    if (kind == "document") {
        if (json_field[node, "V"] != 2 || !((node, "L") in json_field))
            return fail("unsupported JSON layout version or missing root")
        return json_field[node, "L"]
    }

    if (!((node, "t") in json_field) || !((node, "w") in json_field) ||
        !((node, "h") in json_field) || !((node, "x") in json_field) ||
        !((node, "y") in json_field))
        return fail("missing JSON cell field")
    if (json_field[node, "w"] < 1 || json_field[node, "h"] < 1)
        return fail("JSON cell dimensions must be positive")
    node_width[node] = json_field[node, "w"]
    node_height[node] = json_field[node, "h"]
    node_x[node] = json_field[node, "x"]
    node_y[node] = json_field[node, "y"]
    node_tree[node] = current_tree
    type = json_field[node, "t"]
    if (type == "p") {
        if ((node, "c") in json_field)
            return fail("JSON pane cannot have children")
        pane = json_field[node, "I"]
        if (pane !~ /^%(0|[1-9][0-9]*)$/ || substr(pane, 2) + 0 > 4294967295)
            return fail("invalid JSON pane id")
        node_kind[node] = "leaf"
        node_pane[node] = substr(pane, 2) + 0
    } else if (type == "h" || type == "v") {
        if (node_count[node] < 2 || (node, "I") in json_field ||
            (node, "i") in json_field || (node, "a") in json_field || (node, "l") in json_field)
            return fail("invalid JSON container")
        node_kind[node] = (type == "h" ? "left_right" : "top_bottom")
    } else
        return fail("unsupported JSON cell type")
    return node
}

function parse_uint(require_positive, field_name,    start, c, text, value) {
    start = cursor
    while (cursor <= source_length) {
        c = substr(source, cursor, 1)
        if (c < "0" || c > "9")
            break
        cursor++
    }
    if (cursor == start) {
        fail("missing " field_name)
        return -1
    }
    text = substr(source, start, cursor - start)
    value = text + 0
    if (require_positive && value < 1) {
        fail(field_name " must be positive")
        return -1
    }
    return value
}

function expect(character, description) {
    if (substr(source, cursor, 1) != character)
        return fail("expected " description)
    cursor++
    return 1
}

function parse_cell(    node, width, height, x, y, token, closing, kind, count, child, pane) {
    width = parse_uint(1, "width")
    if (width < 0 || !expect("x", "x after width"))
        return 0
    height = parse_uint(1, "height")
    if (height < 0 || !expect(comma, "comma after height"))
        return 0
    x = parse_uint(0, "x offset")
    if (x < 0 || !expect(comma, "comma after x offset"))
        return 0
    y = parse_uint(0, "y offset")
    if (y < 0)
        return 0

    node = ++next_node
    node_width[node] = width
    node_height[node] = height
    node_x[node] = x
    node_y[node] = y
    node_tree[node] = current_tree

    token = substr(source, cursor, 1)
    if (token == comma) {
        cursor++
        pane = parse_uint(0, "pane id")
        if (pane < 0)
            return 0
        node_kind[node] = "leaf"
        node_pane[node] = pane
        return node
    }

    if (token != "{" && token != "[")
        return fail("expected pane id or child container")

    if (token == "{") {
        kind = "left_right"
        closing = "}"
    } else {
        kind = "top_bottom"
        closing = "]"
    }
    node_kind[node] = kind
    cursor++

    count = 0
    while (1) {
        child = parse_cell()
        if (!child)
            return 0
        node_child[node, ++count] = child

        token = substr(source, cursor, 1)
        if (token == closing) {
            cursor++
            break
        }
        if (token != comma)
            return fail("expected child separator or closing delimiter")
        cursor++
    }
    node_count[node] = count
    if (count < 2)
        return fail("container must have at least two children")
    return node
}

function validate_node(node, tree_id,    kind, count, i, child, previous, total, pane) {
    kind = node_kind[node]
    if (kind == "leaf") {
        pane = node_pane[node]
        if ((tree_id, pane) in seen_pane)
            return fail("duplicate pane id " pane)
        seen_pane[tree_id, pane] = 1
        pane_node[tree_id, pane] = node
        return 1
    }

    count = node_count[node]
    if (count < 2)
        return fail("container must have at least two children")

    total = count - 1
    for (i = 1; i <= count; i++) {
        child = node_child[node, i]
        if (!validate_node(child, tree_id))
            return 0

        if (kind == "left_right") {
            if (node_height[child] != node_height[node] || node_y[child] != node_y[node])
                return fail("left-right child height or y offset is inconsistent")
            if (i == 1) {
                if (node_x[child] != node_x[node])
                    return fail("left-right first child offset is inconsistent")
            } else if (node_x[child] != node_x[previous] + node_width[previous] + 1)
                return fail("left-right child offsets are not continuous")
            total += node_width[child]
        } else if (kind == "top_bottom") {
            if (node_width[child] != node_width[node] || node_x[child] != node_x[node])
                return fail("top-bottom child width or x offset is inconsistent")
            if (i == 1) {
                if (node_y[child] != node_y[node])
                    return fail("top-bottom first child offset is inconsistent")
            } else if (node_y[child] != node_y[previous] + node_height[previous] + 1)
                return fail("top-bottom child offsets are not continuous")
            total += node_height[child]
        } else
            return fail("unsupported node kind")
        previous = child
    }

    if (kind == "left_right" && total != node_width[node])
        return fail("left-right child widths do not fill parent")
    if (kind == "top_bottom" && total != node_height[node])
        return fail("top-bottom child heights do not fill parent")
    return 1
}

function topology(node,    result, i) {
    if (node_kind[node] == "leaf")
        return "LEAF:" node_pane[node]

    result = (node_kind[node] == "left_right" ? "LR(" : "TB(")
    for (i = 1; i <= node_count[node]; i++) {
        if (i > 1)
            result = result comma
        result = result topology(node_child[node, i])
    }
    return result ")"
}

function structure(node,    result, i) {
    if (node_kind[node] == "leaf")
        return "LEAF"

    result = (node_kind[node] == "left_right" ? "LR(" : "TB(")
    for (i = 1; i <= node_count[node]; i++) {
        if (i > 1)
            result = result comma
        result = result structure(node_child[node, i])
    }
    return result ")"
}

function same_pane_set(reference, current,    pane, i) {
    if (node_kind[reference] == "leaf") {
        pane = node_pane[reference]
        return ((2, pane) in seen_pane)
    }
    for (i = 1; i <= node_count[reference]; i++) {
        if (!same_pane_set(node_child[reference, i], current))
            return 0
    }
    return 1
}

function copy_pane_order(reference, current,    i) {
    if (node_kind[reference] == "leaf") {
        node_pane[reference] = node_pane[current]
        return
    }
    for (i = 1; i <= node_count[reference]; i++)
        copy_pane_order(node_child[reference, i], node_child[current, i])
}

function serialize(node,    result, i) {
    result = node_width[node] "x" node_height[node] comma node_x[node] comma node_y[node]
    if (node_kind[node] == "leaf")
        return result comma node_pane[node]

    result = result (node_kind[node] == "left_right" ? "{" : "[")
    for (i = 1; i <= node_count[node]; i++) {
        if (i > 1)
            result = result comma
        result = result serialize(node_child[node, i])
    }
    return result (node_kind[node] == "left_right" ? "}" : "]")
}

function validate_json_metadata(node, tree_id,    pane_index, last, i) {
    if (node_kind[node] != "leaf") {
        for (i = 1; i <= node_count[node]; i++) {
            if (!validate_json_metadata(node_child[node, i], tree_id))
                return 0
        }
        return 1
    }
    if (!((node, "i") in json_field))
        return fail("missing JSON pane index")
    pane_index = json_field[node, "i"]
    if (pane_index > 2147483647 || (tree_id, pane_index) in seen_index)
        return fail("invalid or duplicate JSON pane index")
    seen_index[tree_id, pane_index] = 1
    if ((node, "a") in json_field) {
        if (json_field[node, "a"] && ++active_count[tree_id] > 1)
            return fail("multiple active JSON panes")
    } else if ((node, "l") in json_field) {
        last = json_field[node, "l"]
        if (last > 2147483647 || (tree_id, last) in seen_last)
            return fail("invalid or duplicate JSON last-pane index")
        seen_last[tree_id, last] = 1
    }
    return 1
}

# Copy metadata by pane identity, not tree position: tmux assigns v2 cells by
# their i fields, whereas the classic format ignores the encoded pane IDs.
function serialize_json(node, metadata_tree,    type, result, metadata, i) {
    type = (node_kind[node] == "leaf" ? "p" : (node_kind[node] == "left_right" ? "h" : "v"))
    result = "{\"t\":\"" type "\",\"w\":" node_width[node] ",\"h\":" node_height[node] ",\"x\":" node_x[node] ",\"y\":" node_y[node]
    if (node_kind[node] == "leaf") {
        metadata = pane_node[metadata_tree, node_pane[node]]
        if ((metadata, "a") in json_field)
            result = result ",\"a\":" (json_field[metadata, "a"] ? "true" : "false")
        else if ((metadata, "l") in json_field)
            result = result ",\"l\":" json_field[metadata, "l"]
        return result ",\"i\":" json_field[metadata, "i"] ",\"I\":\"%" node_pane[node] "\"}"
    }
    result = result ",\"c\":["
    for (i = 1; i <= node_count[node]; i++) {
        if (i > 1)
            result = result comma
        result = result serialize_json(node_child[node, i], metadata_tree)
    }
    return result "]}"
}

function maximum(left, right) {
    return left > right ? left : right
}

function calculate_minimum(node,    kind, count, i, child, width, height) {
    kind = node_kind[node]
    if (kind == "leaf") {
        node_min_width[node] = 1
        node_min_height[node] = 1
        return
    }

    count = node_count[node]
    if (kind == "left_right") {
        width = count - 1
        height = 1
        for (i = 1; i <= count; i++) {
            child = node_child[node, i]
            calculate_minimum(child)
            width += node_min_width[child]
            height = maximum(height, node_min_height[child])
        }
    } else {
        width = 1
        height = count - 1
        for (i = 1; i <= count; i++) {
            child = node_child[node, i]
            calculate_minimum(child)
            width = maximum(width, node_min_width[child])
            height += node_min_height[child]
        }
    }
    node_min_width[node] = width
    node_min_height[node] = height
}

# Allocate total cells across a container's children. A largest-remainder pass
# is repeated after children that need their structural minimum are fixed.
function allocate_children(node, total, axis,    count, i, child, minimum, required, active_count, remaining, weight_sum, ideal, floor_sum, extras, best, best_fraction, fixed_any) {
    count = node_count[node]
    required = 0
    active_count = count
    remaining = total

    for (i = 1; i <= count; i++) {
        child = node_child[node, i]
        minimum = (axis == "width" ? node_min_width[child] : node_min_height[child])
        allocation_min[node, i] = minimum
        allocation_active[node, i] = 1
        allocation_value[node, i] = 0
        required += minimum
    }
    if (total < required)
        return 0

    while (active_count > 0) {
        weight_sum = 0
        for (i = 1; i <= count; i++) {
            if (!allocation_active[node, i])
                continue
            child = node_child[node, i]
            weight_sum += (axis == "width" ? node_width[child] : node_height[child])
        }

        floor_sum = 0
        for (i = 1; i <= count; i++) {
            if (!allocation_active[node, i])
                continue
            child = node_child[node, i]
            ideal = remaining * (axis == "width" ? node_width[child] : node_height[child]) / weight_sum
            allocation_floor[node, i] = int(ideal)
            allocation_fraction[node, i] = ideal - int(ideal)
            allocation_bonus[node, i] = 0
            floor_sum += int(ideal)
        }

        extras = remaining - floor_sum
        while (extras > 0) {
            best = 0
            best_fraction = -1
            for (i = 1; i <= count; i++) {
                if (!allocation_active[node, i] || allocation_bonus[node, i])
                    continue
                if (allocation_fraction[node, i] > best_fraction + 0.000000000001) {
                    best = i
                    best_fraction = allocation_fraction[node, i]
                }
            }
            if (!best)
                return 0
            allocation_bonus[node, best] = 1
            extras--
        }

        fixed_any = 0
        for (i = 1; i <= count; i++) {
            if (!allocation_active[node, i])
                continue
            allocation_candidate[node, i] = allocation_floor[node, i] + allocation_bonus[node, i]
            if (allocation_candidate[node, i] < allocation_min[node, i]) {
                allocation_value[node, i] = allocation_min[node, i]
                remaining -= allocation_min[node, i]
                allocation_active[node, i] = 0
                active_count--
                fixed_any = 1
            }
        }

        if (!fixed_any) {
            for (i = 1; i <= count; i++) {
                if (allocation_active[node, i])
                    allocation_value[node, i] = allocation_candidate[node, i]
            }
            return 1
        }
        if (active_count == 0)
            return remaining == 0
    }
    return remaining == 0
}

function scale_node(node, width, height, x, y,    kind, count, available, i, child, child_width, child_height, child_x, child_y) {
    if (width < node_min_width[node] || height < node_min_height[node])
        return 0

    node_width[node] = width
    node_height[node] = height
    node_x[node] = x
    node_y[node] = y
    kind = node_kind[node]
    if (kind == "leaf")
        return 1

    count = node_count[node]
    if (kind == "left_right") {
        available = width - (count - 1)
        if (!allocate_children(node, available, "width"))
            return 0
        child_x = x
        for (i = 1; i <= count; i++) {
            child = node_child[node, i]
            child_width = allocation_value[node, i]
            if (!scale_node(child, child_width, height, child_x, y))
                return 0
            child_x += child_width + 1
        }
    } else {
        available = height - (count - 1)
        if (!allocate_children(node, available, "height"))
            return 0
        child_y = y
        for (i = 1; i <= count; i++) {
            child = node_child[node, i]
            child_height = allocation_value[node, i]
            if (!scale_node(child, width, child_height, x, child_y))
                return 0
            child_y += child_height + 1
        }
    }
    return 1
}

function byte_value(character) {
    if (character >= "0" && character <= "9")
        return 48 + character
    if (character == comma)
        return 44
    if (character == "x")
        return 120
    if (character == "{")
        return 123
    if (character == "}")
        return 125
    if (character == "[")
        return 91
    if (character == "]")
        return 93
    return -1
}

function checksum(body,    sum, i, byte, low_bit) {
    sum = 0
    for (i = 1; i <= length(body); i++) {
        byte = byte_value(substr(body, i, 1))
        if (byte < 0)
            return "unsupported"
        low_bit = sum % 2
        sum = int(sum / 2) + low_bit * 32768
        sum = (sum + byte) % 65536
    }
    return sprintf("%04x", sum)
}
