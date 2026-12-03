/*
 * Arturo: a thin layer over libyaml's event API
 * (so that the Nim side doesn't have to deal with its structs & unions)
 */

#include <stdlib.h>
#include <string.h>

#include "yaml.h"

/*
 * Reader
 */

typedef struct {
    yaml_parser_t parser;
    yaml_event_t  event;
    int           hasEvent;
} ayaml_reader;

ayaml_reader* ayaml_reader_new(const unsigned char* input, size_t size) {
    ayaml_reader* r = (ayaml_reader*)calloc(1, sizeof(ayaml_reader));
    if (!r) return NULL;
    if (!yaml_parser_initialize(&r->parser)) {
        free(r);
        return NULL;
    }
    yaml_parser_set_input_string(&r->parser, input, size);
    return r;
}

void ayaml_reader_free(ayaml_reader* r) {
    if (!r) return;
    if (r->hasEvent) yaml_event_delete(&r->event);
    yaml_parser_delete(&r->parser);
    free(r);
}

/* the next event's type (yaml_event_type_t), or -1 on error */
int ayaml_next(ayaml_reader* r) {
    if (r->hasEvent) {
        yaml_event_delete(&r->event);
        r->hasEvent = 0;
    }
    if (!yaml_parser_parse(&r->parser, &r->event)) return -1;
    r->hasEvent = 1;
    return (int)r->event.type;
}

const char* ayaml_scalar(ayaml_reader* r, size_t* len) {
    *len = r->event.data.scalar.length;
    return (const char*)r->event.data.scalar.value;
}

/* 1: plain, anything else: quoted or block (i.e. always a string) */
int ayaml_scalar_style(ayaml_reader* r) {
    return (int)r->event.data.scalar.style;
}

const char* ayaml_tag(ayaml_reader* r) {
    switch (r->event.type) {
        case YAML_SCALAR_EVENT:         return (const char*)r->event.data.scalar.tag;
        case YAML_SEQUENCE_START_EVENT: return (const char*)r->event.data.sequence_start.tag;
        case YAML_MAPPING_START_EVENT:  return (const char*)r->event.data.mapping_start.tag;
        default:                        return NULL;
    }
}

/* the anchor of a scalar/sequence/mapping - or the one an alias refers to */
const char* ayaml_anchor(ayaml_reader* r) {
    switch (r->event.type) {
        case YAML_SCALAR_EVENT:         return (const char*)r->event.data.scalar.anchor;
        case YAML_SEQUENCE_START_EVENT: return (const char*)r->event.data.sequence_start.anchor;
        case YAML_MAPPING_START_EVENT:  return (const char*)r->event.data.mapping_start.anchor;
        case YAML_ALIAS_EVENT:          return (const char*)r->event.data.alias.anchor;
        default:                        return NULL;
    }
}

const char* ayaml_error(ayaml_reader* r) {
    return r->parser.problem ? r->parser.problem : "invalid YAML";
}

/* 1-based, like in any editor */
size_t ayaml_error_line(ayaml_reader* r)   { return r->parser.problem_mark.line + 1; }
size_t ayaml_error_column(ayaml_reader* r) { return r->parser.problem_mark.column + 1; }

/*
 * Writer
 */

typedef struct {
    yaml_emitter_t emitter;
    yaml_event_t   event;
    char*          buffer;
    size_t         length;
    size_t         capacity;
} ayaml_writer;

static int ayaml_write_handler(void* data, unsigned char* chunk, size_t size) {
    ayaml_writer* w = (ayaml_writer*)data;
    if (w->length + size + 1 > w->capacity) {
        size_t capacity = w->capacity ? w->capacity : 256;
        while (w->length + size + 1 > capacity) capacity *= 2;
        char* buffer = (char*)realloc(w->buffer, capacity);
        if (!buffer) return 0;
        w->buffer = buffer;
        w->capacity = capacity;
    }
    memcpy(w->buffer + w->length, chunk, size);
    w->length += size;
    w->buffer[w->length] = '\0';
    return 1;
}

ayaml_writer* ayaml_writer_new(int indent) {
    ayaml_writer* w = (ayaml_writer*)calloc(1, sizeof(ayaml_writer));
    if (!w) return NULL;
    if (!yaml_emitter_initialize(&w->emitter)) {
        free(w);
        return NULL;
    }
    yaml_emitter_set_output(&w->emitter, ayaml_write_handler, w);
    yaml_emitter_set_unicode(&w->emitter, 1);
    yaml_emitter_set_indent(&w->emitter, indent);
    yaml_emitter_set_width(&w->emitter, -1);        /* no line wrapping */
    yaml_emitter_set_break(&w->emitter, YAML_LN_BREAK);
    return w;
}

void ayaml_writer_free(ayaml_writer* w) {
    if (!w) return;
    yaml_emitter_delete(&w->emitter);
    free(w->buffer);
    free(w);
}

const char* ayaml_writer_output(ayaml_writer* w, size_t* len) {
    *len = w->length;
    return w->buffer ? w->buffer : "";
}

const char* ayaml_writer_error(ayaml_writer* w) {
    return w->emitter.problem ? w->emitter.problem : "could not generate YAML";
}

/* each of these returns 1 on success, 0 on error */

int ayaml_emit_start(ayaml_writer* w) {
    if (!yaml_stream_start_event_initialize(&w->event, YAML_UTF8_ENCODING)) return 0;
    if (!yaml_emitter_emit(&w->emitter, &w->event)) return 0;
    if (!yaml_document_start_event_initialize(&w->event, NULL, NULL, NULL, 1)) return 0;
    return yaml_emitter_emit(&w->emitter, &w->event);
}

int ayaml_emit_end(ayaml_writer* w) {
    if (!yaml_document_end_event_initialize(&w->event, 1)) return 0;
    if (!yaml_emitter_emit(&w->emitter, &w->event)) return 0;
    if (!yaml_stream_end_event_initialize(&w->event)) return 0;
    if (!yaml_emitter_emit(&w->emitter, &w->event)) return 0;
    return yaml_emitter_flush(&w->emitter);
}

/* style: a yaml_scalar_style_t (0: let libyaml choose) */
int ayaml_emit_scalar(ayaml_writer* w, const char* value, size_t len, int style) {
    if (!yaml_scalar_event_initialize(&w->event, NULL, NULL,
            (yaml_char_t*)value, (int)len, 1, 1, (yaml_scalar_style_t)style)) return 0;
    return yaml_emitter_emit(&w->emitter, &w->event);
}

int ayaml_emit_sequence_start(ayaml_writer* w, int flow) {
    if (!yaml_sequence_start_event_initialize(&w->event, NULL, NULL, 1,
            flow ? YAML_FLOW_SEQUENCE_STYLE : YAML_BLOCK_SEQUENCE_STYLE)) return 0;
    return yaml_emitter_emit(&w->emitter, &w->event);
}

int ayaml_emit_sequence_end(ayaml_writer* w) {
    if (!yaml_sequence_end_event_initialize(&w->event)) return 0;
    return yaml_emitter_emit(&w->emitter, &w->event);
}

int ayaml_emit_mapping_start(ayaml_writer* w, int flow) {
    if (!yaml_mapping_start_event_initialize(&w->event, NULL, NULL, 1,
            flow ? YAML_FLOW_MAPPING_STYLE : YAML_BLOCK_MAPPING_STYLE)) return 0;
    return yaml_emitter_emit(&w->emitter, &w->event);
}

int ayaml_emit_mapping_end(ayaml_writer* w) {
    if (!yaml_mapping_end_event_initialize(&w->event)) return 0;
    return yaml_emitter_emit(&w->emitter, &w->event);
}
