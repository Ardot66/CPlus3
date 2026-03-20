module firstproject;
import std::io, std::io::path;
import std::collections::list;
import std::collections::set;
import std::core::mem::allocator;
import std::core::dstring;
import ts;
import tree_sitter_c;
import libc;
import arg_list;

alias HashSetString = HashSet{String};

struct Symbols 
{
	TSSymbol declaration;
	TSSymbol type_definition;
	TSSymbol expression_statement;
	TSSymbol primitive_type;
	TSSymbol function_declarator;
	TSSymbol struct_specifier;
	TSSymbol enum_specifier;
	TSSymbol union_specifier;
	TSSymbol field_declaration_list;
	TSSymbol field_declaration;
	TSSymbol parenthesized_declarator;
	TSSymbol pointer_declarator;
	TSSymbol array_declarator;
	TSSymbol parameter_declaration;
	TSSymbol type_identifier;
	TSSymbol field_identifier;
	TSSymbol identifier;
	TSSymbol parameter_list;
	TSSymbol sized_type_specifier;
	TSSymbol comment;
	TSSymbol preproc_def;
	TSSymbol preproc_call;
	TSSymbol preproc_function_def;
}

fn TSSymbol get_symbol(TSLanguage *lang, ZString name) {
	TSSymbol symbol = ts::language_symbol_for_name(lang, name, (uint)name.len(), true);
	if((uint)symbol == 0) {
		unreachable("Symbol '%s' does not exist", name);
	}
	return symbol;
}

macro Symbols populate_symbols(TSLanguage *lang)
{
	Symbols symbols;
	TSSymbol symbol;
	$foreach $ref : Symbols.membersof:
		symbols.$eval($ref.nameof) = get_symbol(lang, $ref.nameof); 
	$endforeach
	return symbols;
}

struct Fields
{
	TSFieldId type;
	TSFieldId body;
	TSFieldId name;
	TSFieldId declarator;
	TSFieldId parameters;
}

fn TSFieldId get_field(TSLanguage *lang, ZString name) {
	TSFieldId id = ts::language_field_id_for_name(lang, name, (uint)name.len());
	if((uint)id == 0) {
		unreachable("Field '%s' does not exist", name);
	}
	return id;
}

macro Fields populate_fields(TSLanguage *lang)
{
	Fields fields;
	TSFieldId field;
	$foreach $ref : Fields.membersof:
		fields.$eval($ref.nameof) = get_field(lang, $ref.nameof); 
	$endforeach
	return fields;
}

struct ParseData 
{
	TSLanguage *lang;
	Symbols symbols;
	Fields fields;
	File output;
	String input;
}

fn String TSNode.text(self, String file){
	return file[ts::node_start_byte(self)..ts::node_end_byte(self) - 1];
}

fn TSQuery *create_query(TSLanguage *p_lang, String p_query_string) {
	uint error_offset;
	TSQueryError error;
	TSQuery *query = ts::query_new(p_lang, p_query_string.ptr, p_query_string.len, &error_offset, &error);
	if(query == null) {
		io::printfn("Error: %s at '%s'", error.nameof, p_query_string[error_offset..]);
		unreachable("Failed to generate query");
	}

	return query;
}

fn bool split(String p_string, char[] p_splitters, usz *r_index, String *r_string) {
	bool started = false;
	usz start_index;
	for(; *r_index < p_string.len; *r_index += 1) {
		char cur = p_string[*r_index];
		bool splitter = false;
		for(usz i = 0; i < p_splitters.len; i++) {
			splitter |= p_splitters[i] == cur;
		}
		
		if(started && splitter) {
			*r_string = p_string[start_index..*r_index - 1];
			*r_index += 1;
			return true;
		} else if (!started && !splitter) {
			started = true;
			start_index = *r_index;
		}
	}

	if(started && *r_index == p_string.len) {
		*r_string = p_string[start_index..p_string.len - 1];
		return true;
	}

	return false;
}

fn void parse_indent(ParseData *p_data, uint indent)
{
	for(int i = 0; i < indent; i++) {
		io::fprintf(&p_data.output, "    ")!!;
	}
}

fn void parse_print(ParseData *p_data, String format, args...)
{
	io::fprintf(&p_data.output, format, ...args)!!;
}

fn void TSNode.parse_comment(self, ParseData *p_data, uint indent)
{
	String comment = self.text(p_data.input);
	TSNode next_sibling = ts::node_next_named_sibling(self);
	if(!ts::node_is_null(next_sibling) && ts::node_symbol(next_sibling) != p_data.symbols.comment && comment.starts_with("/*")) {
		comment[0] = '<';
		comment[^1] = '>';
	}

	parse_print(p_data, "\n");
	for(usz i, String line; split(comment, "\n", &i, &line);) {
		parse_indent(p_data, indent);
		parse_print(p_data, "%s\n", line);
	}
}

faultdef NODE_NOT_FOUND;
fn TSNode? TSNode.find_child_recursive(self, TSSymbol symbol)
{
	if(ts::node_symbol(self) == symbol) {
		return self;
	}

	uint child_count = ts::node_named_child_count(self);
	for(int i = 0; i < child_count; i++) {
		if(try TSNode found = ts::node_named_child(self, i).find_child_recursive(symbol)) {
			return found;
		}
	}

	return NODE_NOT_FOUND~;	
}

fn void parse_type(ParseData *p_data, TSNode p_type, String p_declaration, String p_identifier)
{
	p_type.parse(p_data, 0);
	parse_print(p_data, "%s%s", p_declaration[..p_identifier.ptr - p_declaration.ptr - 1], p_declaration[p_identifier.len + p_identifier.ptr - p_declaration.ptr..]);
}

fn void TSNode.parse(self, ParseData *p_data, uint indent)
{
	if(ts::node_is_null(self)) {
		unreachable("Null node when parsing");
	}

	String body_name = "";
	switch (ts::node_symbol(self)) {
		case p_data.symbols.declaration:
			TSNode type = ts::node_child_by_field_id(self, p_data.fields.type);
			TSNode declarator = ts::node_child_by_field_id(self, p_data.fields.declarator);
			if(try TSNode func_declarator = declarator.find_child_recursive(p_data.symbols.function_declarator)) {
				parse_print(p_data, "extern fn ");
			}
			type.parse(p_data, indent);
			parse_print(p_data, " ");
			declarator.parse(p_data, indent);
			parse_print(p_data, ";\n");
		case p_data.symbols.function_declarator: @pool() {
			String identifier = ts::node_child_by_field_id(self, p_data.fields.declarator).text(p_data.input);
			parse_print(p_data, identifier.pascal_to_snake_copy(tmem));
			ts::node_child_by_field_id(self, p_data.fields.parameters).parse(p_data, indent);
			parse_print(p_data, " @cname(\"%s\")", identifier);
		};
		case p_data.symbols.type_definition:
			TSNode type = ts::node_child_by_field_id(self, p_data.fields.type);
			TSNode declarator = ts::node_child_by_field_id(self, p_data.fields.declarator);
			if(ts::node_symbol(declarator) == p_data.symbols.function_declarator) {
				parse_indent(p_data, indent);
				parse_print(p_data, "alias ");
				// This abomination travels down the tree, finding the parenthesized_declarator, 
				// the pointer_declarator, and finally the underlying type_identifier.
				ts::node_child_by_field_id(ts::node_named_child(ts::node_child_by_field_id(declarator, p_data.fields.declarator), 0), p_data.fields.declarator).parse(p_data, indent);
				parse_print(p_data, " = fn ");
				type.parse(p_data, indent);
				ts::node_child_by_field_id(declarator, p_data.fields.parameters).parse(p_data, indent);
				parse_print(p_data, ";\n");
			} else if (ts::node_symbol(type) == p_data.symbols.struct_specifier && !ts::node_is_null(ts::node_child_by_field_id(type, p_data.fields.body))) {
				type.parse(p_data, indent);
			} else {
				parse_indent(p_data, indent);
				String identifier = declarator.find_child_recursive(p_data.symbols.type_identifier).text(p_data.input)!!;
				String pascal_identifier = identifier;
				pascal_identifier.convert_snake_to_pascal();
				parse_print(p_data, "alias %s = ", pascal_identifier);
				if(ts::node_symbol(type) == p_data.symbols.struct_specifier && (type.find_child_recursive(p_data.symbols.type_identifier).text(p_data.input) ?? "") == identifier) {
					// This handles this edge case: typedef struct x x;
					parse_print(p_data, "void");
				} else {
					parse_type(p_data, type, declarator.text(p_data.input), identifier);
				}
				parse_print(p_data, ";\n");
			}
		case p_data.symbols.enum_specifier:
			body_name = "\nconstdef ";
			nextcase p_data.symbols.struct_specifier;
		case p_data.symbols.union_specifier:
			body_name = "\nunion ";
			nextcase p_data.symbols.struct_specifier;
		case p_data.symbols.struct_specifier:
			if(body_name == "") {
				body_name = "\nstruct ";
			}

			TSNode name = ts::node_child_by_field_id(self, p_data.fields.name);
			TSNode body = ts::node_child_by_field_id(self, p_data.fields.body);

			TSNode parent = ts::node_parent(self);
			TSSymbol parent_symbol = ts::node_symbol(parent);
			if(parent_symbol == p_data.symbols.field_declaration || parent_symbol == p_data.symbols.type_definition || !ts::node_is_null(body)) {
				if(!ts::node_is_null(body)) {
					parse_indent(p_data, indent);
					parse_print(p_data, body_name);
				}

				if(!ts::node_is_null(name)) {
					name.parse(p_data, indent);
				}

				if(!ts::node_is_null(body)) {
					parse_indent(p_data, indent);
					parse_print(p_data, "\n{\n");
					body.parse(p_data, indent + 1);
					parse_indent(p_data, indent);
					parse_print(p_data, "}\n");
				}
			} else {
				parse_indent(p_data, indent);
				parse_print(p_data, "alias ");
				name.parse(p_data, indent);
				parse_print(p_data, " = void;\n");
			}
		case p_data.symbols.field_declaration_list:
			uint named_child_count = ts::node_named_child_count(self);
			for(uint i = 0; i < named_child_count; i++) {
				ts::node_named_child(self, i).parse(p_data, indent);
			}
		case p_data.symbols.field_declaration:
			parse_indent(p_data, indent);
			TSNode declarator = ts::node_child_by_field_id(self, p_data.fields.declarator);
			String identifier = declarator.find_child_recursive(p_data.symbols.field_identifier).text(p_data.input)!!;
			parse_type(p_data, ts::node_child_by_field_id(self, p_data.fields.type), declarator.text(p_data.input), identifier);
			parse_print(p_data, " %s;\n", identifier);
		case p_data.symbols.parameter_list:
			parse_print(p_data, "(");
			uint named_child_count = ts::node_named_child_count(self);
			for(uint i = 0; i < named_child_count; i++) {
				TSNode child = ts::node_named_child(self, i);
				if(child.text(p_data.input) == "void") {
					continue;
				}
				child.parse(p_data, indent);
				if(i + 1 < named_child_count) {
					parse_print(p_data, ", ");
				}
			}
			parse_print(p_data, ")");
		case p_data.symbols.parameter_declaration:
			TSNode declarator = ts::node_child_by_field_id(self, p_data.fields.declarator);
			String declarator_text, identifier_text;
			if(!ts::node_is_null(declarator)) {
				declarator_text = declarator.text(p_data.input);
				identifier_text = declarator.find_child_recursive(p_data.symbols.identifier).text(p_data.input) ?? declarator_text;
			}

			parse_type(p_data, ts::node_child_by_field_id(self, p_data.fields.type), declarator_text, identifier_text);
			if(!ts::node_is_null(declarator)) {
				parse_print(p_data, " %s", identifier_text);
			}
		case p_data.symbols.pointer_declarator:
		case p_data.symbols.array_declarator:
			parse_print(p_data, "*");
			ts::node_child_by_field_id(self, p_data.fields.declarator).parse(p_data, indent);
		case p_data.symbols.sized_type_specifier:
			// TODO: Clean up this mess and set up fixes for other int types.

			String size_specifier = ts::node_child(self, 0).text(p_data.input);
			// Would get by field ID, but it seems that the type isn't always named for some reason.
			TSNode type = ts::node_child(self, 1);
			if(!ts::node_is_null(type)) {
				String text = type.text(p_data.input);
				if(text != "char") {
					if(size_specifier == "unsigned") {
						parse_print(p_data, "u");
					}
				}

				if(ts::node_is_named(type)) {
					type.parse(p_data, indent);
				} else {
					parse_print(p_data, text);
				}
			} else {
				// In this case it's probably a 'unsigned' without a type qualifier, so uint is the
				// best bet.
				parse_print(p_data, "uint");
			}
		case p_data.symbols.primitive_type:
			String text = self.text(p_data.input);
			switch (text) {
				case "int8_t": text = "ichar";
				case "int16_t": text = "short";
				case "int32_t": text = "int";
				case "int64_t": text = "long";
				case "uint8_t": text = "char";
				case "uint16_t": text = "ushort";
				case "uint32_t": text = "uint";
				case "uint64_t": text = "ulong";
				case "intptr_t": text = "iptr";
				case "uintptr_t": text = "uptr";
				case "ssize_t": text = "isz";
				case "size_t": text = "usz";
			}
			parse_print(p_data, text);
		case p_data.symbols.type_identifier: @pool() {
			parse_print(p_data, self.text(p_data.input).snake_to_pascal_copy(tmem));
		};
		case p_data.symbols.identifier:
		case p_data.symbols.field_identifier:
			parse_print(p_data, self.text(p_data.input));
		case p_data.symbols.comment:
			TSNode next_sibling = ts::node_next_named_sibling(self);
			if(!ts::node_is_null(next_sibling) && ts::node_symbol(next_sibling) == p_data.symbols.preproc_def) {
				break;
			}

			self.parse_comment(p_data, indent);
		case p_data.symbols.preproc_def:
		case p_data.symbols.expression_statement:
		case p_data.symbols.preproc_call:
		case p_data.symbols.preproc_function_def:
			break;
		default:
			io::printfn("Unexpected symbol '%s' in '%s'", ts::language_symbol_name(p_data.lang, ts::node_symbol(self)), self.text(p_data.input));
	}
}

fn void? translate_file(String file_name, String module_name, HashSetString *exclude_defs, String gcc_args, bool dump_intermediary, bool dump_nodes) {
	io::printfn("Translating %s as module %s", file_name, module_name);

	Path? temp_dir;
	@pool() {
		temp_dir = path::temp_directory(tmem).append(mem, "/c_to_c3");
		if(catch err = temp_dir) {
			unreachable("Failed to find temporary directory with error %s", err.nameof);
		}
	};
	
	if(catch err = path::mkdir(temp_dir)) {
		unreachable("Failed to create temporary directory with error %s", err.nameof);
	}
	defer (void)path::rmtree(temp_dir);

	Path temp_stripped_path = dump_intermediary ? path::new(mem, "intermediary1.h")!! : temp_dir.append(mem, "stripped.h")!!;
	defer temp_stripped_path.free();

	// Adding this random hash to guard comments to be absolutely certain they NEVER conflict.
	const String GUARD_HASH = "ZmFzdGVybGFib3Jjb25zb25hbnR0cmFpbnB1dHRpbmc";
	const String FILE_START_GUARD = "/* FILE START (" +++ GUARD_HASH +++ ") */\n";
	const String INCLUDE_GUARD= "/* INCLUDE (" +++ GUARD_HASH +++ ") */\n";

	do {
		File? input = file::open(file_name, "rb");
		defer (void)input.close();
		if(catch err = input) {
			io::printfn("ERROR: Could not open input file '%s' (%s)", file_name, err.nameof);
			return;
		}

		File output = file::open(temp_stripped_path.str_view(), "wb")!!;
		defer (void)output.close();

		output.write(FILE_START_GUARD)!!;

		bool in_preprocessor = false;
		while (true) {
			char? next_opt = input.read_byte();
			bool at_eof = false;
			if(catch err = next_opt) {
				if(err == io::EOF) {
					at_eof = true;
				} else {
					return err~;
				}
			}
			char next = next_opt ?? ' ';

			if(in_preprocessor && next != ' ') {
				in_preprocessor = false;
				const String INCLUDE = "include";
				char[INCLUDE.len] buf;
				buf[0] = next;
				input.read(buf[1..])!!;
				bool is_include = &buf == INCLUDE;

				if(is_include) {
					// The idea here is that headers must be included for preprocessing to succeed,
					// however we don't want all the other junk that comes with headers. To solve this
					// these guards are added so that header content can be neatly trimmed out later.
					output.write(INCLUDE_GUARD)!!;
				}

				output.write_byte('#')!!;
				output.write(&buf)!!;

				if(is_include) {
					char read;
					while((read = input.read_byte() ?? '\n') != '\n') {
						output.write_byte(read)!!;
					}
					output.write_byte('\n')!!;
					output.write(INCLUDE_GUARD)!!;
				}
				continue;
			}

			if(next == '#') {
				in_preprocessor = true;
			} else {
				output.write_byte(next)!!;
			}

			if(at_eof) {
				break;
			}
		}
	};

	Path temp_done_path = dump_intermediary ? path::new(mem, "intermediary2.h")!! : temp_dir.append(mem, "done.h")!!;
	defer temp_done_path.free();

	@pool() {
		CInt result = libc::system(string::tformat_zstr("gcc -E -P -C -dD -undef %s %s -o %s", gcc_args, temp_stripped_path, temp_done_path));
		if(result) {
			io::printfn("Internal gcc instance exited with code %d, cancelling translation of '%s'", result, file_name);
		}
	};

	ParseData data;

	// Create a parser.
	TSParser *parser = ts::parser_new();
	defer ts::parser_delete(parser);
	data.lang = tree_sitter_c::language();
	ts::parser_set_language(parser, data.lang);

	data.symbols = populate_symbols(data.lang);
	data.fields = populate_fields(data.lang);

	String file_whole = (String)file::load(mem, temp_done_path.str_view())!!;
	defer free(file_whole);
	data.input = file_whole[file_whole.index_of(FILE_START_GUARD)!! + FILE_START_GUARD.len..];

	{
		bool in_include = false;
		usz dest;
		for(usz i; i < data.input.len; i++) {
			String input = data.input[i..];
			const String DEFINE = "#define";
			if(input.starts_with(INCLUDE_GUARD)) {
				i += INCLUDE_GUARD.len;
				in_include = !in_include;
			} else if(input.starts_with(DEFINE) && input[DEFINE.len] != '\n') {
				// This is a temporary (and completely cursed) fix for what seems to be
				// https://github.com/tree-sitter/tree-sitter-c/issues/212
				// An extra newline has to be added after empty defines to avoid the issue.
				bool empty = true;
				int stage;
				usz end;
				for(usz j = i + DEFINE.len; j < data.input.len; j++) {
					char next = data.input[j];
					if(stage == 0 && next != ' ') {
						stage += 1;
						continue;
					} else if(stage == 1 && next == ' ') {
						stage += 1;
						end = j;
					} else if(stage != 2){
						continue;
					}

					if(next == '\n') {
						break;
					} else if(next != ' ') {
						empty = false;
					}
				}
				if(empty) {
					data.input[end] = '\n';
				}
			}

			if(in_include) {
				continue;
			}

			data.input[dest] = data.input[i];
			dest += 1;
		}
		data.input = data.input[..dest - 1];
	}

	String output_file_name = string::format(mem, "%s.c3", file_name[..^3]);
	data.output = file::open(output_file_name, "wb")!!;
	free(output_file_name);
	defer (void)data.output.close();

	TSTree *tree = ts::parser_parse_string(
		parser,
		null,
		data.input.ptr,
		data.input.len
	);
	defer ts::tree_delete(tree);
	TSNode root_node = ts::tree_root_node(tree);

	io::fprintf(&data.output, "module %s;\n\n", module_name)!!;

	TSQueryCursor *cursor = ts::query_cursor_new();
	defer ts::query_cursor_delete(cursor);

	do {
		TSQuery *query = create_query(data.lang,
				"(preproc_def"
				"  name: (identifier) @identifier"
				"  value: (preproc_arg) @arg) @def"
		);
		defer ts::query_delete(query);

		ts::query_cursor_exec(cursor, query, root_node);

		data.output.write("constdef Def\n{\n")!!;

		HashSetString defined;
		defined.init(mem);
		defer defined.free();

		TSQueryMatch match;
		while(ts::query_cursor_next_match(cursor, &match)) {
			TSNode definition = match.captures[0].node;

			TSNode comment = ts::node_prev_sibling(definition);
			if(!ts::node_is_null(comment) && ts::node_symbol(comment) == data.symbols.comment) {
				comment.parse_comment(&data, 1);
			}

			TSNode identifier = match.captures[1].node;
			TSNode value = match.captures[2].node;

			String identifier_text = identifier.text(data.input);
			if(exclude_defs.contains(identifier_text)) {
				continue;
			}

			String value_text = value.text(data.input);
			if(value_text.starts_with("#")) {
				continue;
			}

			bool initialized = false;
			DString dynamic_identifier;
			defer dynamic_identifier.free();
			usz added = 0;
			for(usz i, String val; split(value_text, "()|& ", &i, &val);) {
				if(!defined.contains(val)) {
					continue;
				}

				if(!initialized) {
					dynamic_identifier = dstring::new(mem, value_text);
					initialized = true;
				}

				usz index = val.ptr - value_text.ptr;
				dynamic_identifier.insert_chars_at(index + added, "Def.");
				added += 4;
			}

			if(initialized) {
				value_text = dynamic_identifier.str_view();
			}

			io::fprintf(&data.output, "	%s = %s,\n", identifier_text, value_text)!!;

			if(dump_nodes) {
				ZString string = ts::node_string(definition);
				io::fprintn(&data.output, string)!!;
				free(string);
			}

			defined.add(identifier_text);
		}
		data.output.write("}\n\n")!!;
	};

	uint count = ts::node_named_child_count(root_node);
	for(uint i = 0; i < count; i++) {
		TSNode child = ts::node_named_child(root_node, i);
		child.parse(&data, 0);
		if(dump_nodes) {
			ZString string = ts::node_string(child);
			io::fprintn(&data.output, string)!!;
			free(string);
		}
	}
}

fn int main(String[] p_args)
{
	ArgList arg_list = arg_list::init(mem, p_args);
	defer arg_list.free();

	usz help_opt = arg_list.register_option({"-h", "--help"}, 0, 0);
	usz exclude_def_opt = arg_list.register_option({"-e", "--exclude-def"}, 1, 1);
	usz module_opt = arg_list.register_option({"-m", "--module"}, 1, 1);
	usz dump_intermediary_opt = arg_list.register_option({"-di", "--dump-intermediary"}, 0, 0);
	usz dump_nodes_opt = arg_list.register_option({"-dn", "--dump-nodes"}, 0, 0);
	usz gcc_args_opt = arg_list.register_option({"-g", "--gcc-args"}, 1, 1);

	arg_list.@get_option(help_opt; String[] args) {
		io::printn(
			"usage: cplus3 [file(s)] [-h | --help] [-ed | --exclude-def] [-m | --module] [di | --dump-intermediary] [-dn | -dump-nodes]\n"
			"\n"
			"	Converts the given .h and .c files to .c3 files. Support for .c files is currently very limited.\n"
			"	In its current state, this tool is mostly intended to speed up the process of translating .c and .h files, rather than completely automating the process\n"
			"\n"
			"	-h --help               Display this information.\n"
			"	-e --exclude-def        Exclude a comma-separated list of preprocessor definitions from being included in the final Def constdef.\n"
			"	-m --module             Set the name of the module that files are translated to. By default, the module is derived from the filename.\n"
			"	-g --gcc-args           Pass arguments to the internal gcc instance used for preprocessing. This is useful if you want to define specific preprocessor definitions for preprocssing. Arguments should be passed as a single string.\n"
			"	-di --dump-intermediary Dump intermediary files used for communication with gcc into the current directory when translating. Intermediary1.h is the file passed to gcc, and Intermediary2 is the result of gcc's preprocessing. This is mainly intended for debugging this tool.\n"
			"	-dn --dump-nodes        Dump tree-sitter nodes for every line into the final .c3 files. This is mainly intended for debugging this tool.\n"
		);
		return 0;	
	};

	HashSetString exclude_defs;
	exclude_defs.init(mem);
	defer exclude_defs.free();

	arg_list.@get_option(exclude_def_opt; String[] args) {
		String exclude_list = args[1];
		for(usz i = 0, String exclude; split(exclude_list, " ,", &i, &exclude);) {
			exclude_defs.add(exclude);
		}
	};

	String module_name = "";
	arg_list.@get_option(module_opt; String[] args) {
		module_name = args[1];
	};

	String gcc_args = "";
	arg_list.@get_option(gcc_args_opt; String[] args) {
		gcc_args = args[1];
	};

	bool dump_intermediary = false;
	arg_list.@get_option(dump_intermediary_opt; String[] args) {
		dump_intermediary = true;
	};

	bool dump_nodes = false;
	arg_list.@get_option(dump_nodes_opt; String[] args) {
		dump_nodes = true;
	};

	arg_list.find_claims();

	for(usz i = 1, String arg; arg_list.iterate_unclaimed(&i, &arg);){
		if(!arg.ends_with(".h") && !arg.ends_with(".c")) {
			io::printfn("Warning: cannot parse file '%s'; it must be a .c or .h file", arg);
		}

		String file_name = arg;
		bool module_name_was_blank = false;
		if(module_name == "") {
			module_name_was_blank = true;
			usz? path_end = file_name.rindex_of_char('/');
			if(catch path_end) {
				module_name = file_name[..^3];
			} else {
				module_name = file_name[path_end + 1..^3];
			}
		}

		translate_file(file_name, module_name, &exclude_defs, gcc_args, dump_intermediary, dump_nodes)!!;

		if(module_name_was_blank) {
			module_name = "";
		}
	}

	return 0;
}