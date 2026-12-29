# Build the C library for tree-sitter-va.
#
# The generated parser is not committed (see README.md), so run
# `tree-sitter generate` first, or `make generate` with the CLI on
# your PATH.

LANGUAGE_NAME := tree-sitter-va
VERSION := 0.1.0

SRC_DIR := src
OBJ_DIR := build

PARSER := $(SRC_DIR)/parser.c
SCANNER := $(SRC_DIR)/scanner.c
OBJECTS := $(OBJ_DIR)/parser.o $(OBJ_DIR)/scanner.o

CFLAGS ?= -O2 -std=c11 -fPIC
CPPFLAGS += -I$(SRC_DIR)

.PHONY: all generate clean

all: lib$(LANGUAGE_NAME).a

generate:
	tree-sitter generate

$(PARSER):
	@echo "src/parser.c is generated, not committed. Run: tree-sitter generate" >&2
	@exit 1

$(OBJ_DIR)/%.o: $(SRC_DIR)/%.c $(PARSER)
	@mkdir -p $(OBJ_DIR)
	$(CC) $(CPPFLAGS) $(CFLAGS) -c $< -o $@

lib$(LANGUAGE_NAME).a: $(OBJECTS)
	$(AR) rcs $@ $^

clean:
	rm -rf $(OBJ_DIR) lib$(LANGUAGE_NAME).a
