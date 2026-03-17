module firstproject;
import std::io;
import std::collections::list;
import std::collections::set;
import ts;
import tree_sitter_c;
import libc;

enum Tag
{
	COMMENT,
	MULTILINE_COMMENT,
	WHITESPACE,

	DEFINE,
	INCLUDE,

	PREPROCESSOR,
	TEXT
}

enum ParserState
{
	BLOCK,
	COMMENT,
	MULTILINE_COMMENT,
	WHITESPACE,
	PREPROCESSOR,
	TEXT
}

struct Block
{
	Tag tag;
	char[] contents;
}

alias ListBlock = List{Block};
alias ListChar = List{char};
// alias MapStringString = HashMap{String, String};
alias HashSetString = HashSet{String};

struct FileBlocks
{
	ListBlock blocks;
	DynamicArenaAllocator block_allocator;
}

fn bool is_newline(char c) @inline
{
	return c == '\n';
}

fn bool is_whitespace(char c) @inline 
{
	return c == ' ' || is_newline(c);
}

fn void FileBlocks.add_block(&self, Tag tag, ListChar *contents)
{
	self.blocks.push({
		tag,
		contents.to_array(&self.block_allocator)
	});

	contents.clear();
}

fn void FileBlocks.free(&self)
{
	self.blocks.free();
	self.block_allocator.free();
}

fn bool ListChar.begins_with(&self, String string)
{
	if(string.len > self.size) {
		return false;
	}

	for(isz i = 0; i < string.len; i++) {
		if(self.[i] != string[i]) {
			return false;
		}
	}

	return true;
}

fn bool ListChar.ends_with(&self, String string)
{
	if(string.len > self.size) {
		return false;
	}

	for(isz i = self.size - string.len, isz j = 0; i < self.size; i++, j++) {
		if(self.[i] != string[j]) {
			return false;
		}
	}

	return true;
}

fn void FileBlocks.init(&self, Allocator p_alloc)
{
	self.block_allocator.init(p_alloc, 1024);
	self.blocks.init(p_alloc);
}

fn void FileBlocks.clear(&self)
{
	self.block_allocator.reset();
	self.blocks.clear();
}

fn void? FileBlocks.parse_blocks(&self, String p_filename)
{
	File file = file::open(p_filename, "rb")!;
	defer (void)file.close();

	ListChar block_buf;
	block_buf.init(mem);
	defer block_buf.free();

	ParserState state = BLOCK;
	char prev = ' ';
	while (true) {
		char? next_opt = file.read_byte();
		bool at_eof = false;
		if(catch err = next_opt) {
			if(err == io::EOF) {
				at_eof = true;
			} else {
				return err~;
			}
		} 
		char next = next_opt ?? '\n';

		switch OUTER: (state) {
			case BLOCK:
				if(!at_eof && !is_whitespace(next)) {
					block_buf.push(next);
					continue;
				} else {
					switch {
						case is_newline(prev) && block_buf.begins_with("//"):
							state = COMMENT;
							nextcase OUTER: COMMENT;
						case block_buf.begins_with("#"):
							state = PREPROCESSOR;
							nextcase OUTER: PREPROCESSOR;
						case block_buf.begins_with("/*"):
							state = MULTILINE_COMMENT;
							nextcase OUTER: MULTILINE_COMMENT;
						case !at_eof:
							if(block_buf.size > 0) {
								self.add_block(Tag.TEXT, &block_buf);
							}
							state = WHITESPACE;
							nextcase OUTER: WHITESPACE;
						default:
							break OUTER;
					}
				}
			case COMMENT:
				if(!is_newline(next) && !at_eof) {
					block_buf.push(next);
				} else {
					state = BLOCK;
					self.add_block(Tag.COMMENT, &block_buf);
					nextcase BLOCK;
				}
			case PREPROCESSOR:
				if((!is_newline(next) || prev == '\\') && !at_eof) {
					block_buf.push(next);
				} else {
					state = BLOCK;
					Tag tag;
					switch {
						case block_buf.begins_with("#define"): tag = DEFINE;
						case block_buf.begins_with("#include"): tag = INCLUDE;
						default: tag = PREPROCESSOR;
					}
					self.add_block(tag, &block_buf);
					nextcase BLOCK;
				}
			case MULTILINE_COMMENT:
				if(!block_buf.ends_with("*/") && !at_eof) {
					block_buf.push(next);
				} else {
					state = BLOCK;
					self.add_block(Tag.MULTILINE_COMMENT, &block_buf);
					nextcase BLOCK;
				}
			case WHITESPACE:
				if(!at_eof && is_whitespace(next)) {
					block_buf.push(next);
				} else {
					state = BLOCK;
					self.add_block(WHITESPACE, &block_buf);
					nextcase BLOCK;
				}
			default: unreachable("Invalid parser state: %d", state);
		}

		prev = next;
		if(at_eof) {
			break;
		}
	}
}

fn void? FileBlocks.write_blocks(&self, String p_filename)
{
	File file = file::open(p_filename, "wb")!;
	defer (void)file.close();

	for(int x = 0; x < self.blocks.size; x++)
	{
		Block *block = &self.blocks[x];
		switch (block.tag)
		{
			case COMMENT:
			case MULTILINE_COMMENT:
			case TEXT:
			case WHITESPACE:
			case DEFINE:
			case PREPROCESSOR:
				file.write(block.contents)!;
			case INCLUDE: continue; // Includes are ignored for now.
		}
	}
}

// <*
//  @require p_count <= self.size - p_index
// *>
// fn void List.remove_range(&self, usz p_index, usz p_count)
// {
// 	for(usz i = p_index + p_count; i < self.size; i++) {
// 		self.entries[i - p_count] = self.entries[i];
// 	}

// 	self.size -= p_count;
// }

constdef SplitMode 
{
	BRACKETS_AS_WHITESPACE = 1 << 0,
	COMMAS_AS_WHITESPACE = 2 << 0,
}

fn bool split(String p_string, usz *r_index, String *r_string, SplitMode mode = 0) {
	bool started = false;
	usz start_index;
	usz brackets;
	for(; *r_index < p_string.len; *r_index += 1) {
		char cur = p_string[*r_index];
		bool whitespace = is_whitespace(cur) || 
				(mode & SplitMode.BRACKETS_AS_WHITESPACE) && (cur == '(' || cur == ')') ||
				(mode & SplitMode.COMMAS_AS_WHITESPACE) && cur == ',';

		if(brackets == 0 && started && whitespace) {
			*r_string = p_string[start_index..*r_index - 1];
			return true;
		} else if (!started && !whitespace) {
			started = true;
			start_index = *r_index;
		}

		if(!(mode & SplitMode.BRACKETS_AS_WHITESPACE)) {
			if(cur == '(') {
				brackets += 1;
			} else if (cur == ')') {
				brackets -= 1;
			}
		}
	}

	if(brackets == 0 && started && *r_index == p_string.len) {
		*r_string = p_string[start_index..p_string.len - 1];
		return true;
	}

	return false;
}

fn bool get_arg(String[] p_args, usz p_require_args, usz *r_index, String... p_variants)
{
	for(usz i = 0; i < p_args.len; i++) {
		for(usz j = 0; j < p_variants.len; j++) {
			if(p_args[i] == p_variants[j]) {
				if(p_args.len - i - 1 < p_require_args) {
					io::printfn("Warning: arg %s requires at least %d parameters", p_variants[j], p_require_args);
					return false;
				}

				*r_index = i;
				return true;
			}
		}
	}

	return false;
}

fn int main(String[] p_args)
{
	HashSetString exclude_defs;
	exclude_defs.init(mem);
	defer exclude_defs.free();

	usz arg;
	switch {
		case get_arg(p_args, 1, &arg, "-ed", "--exclude-def"):
			String exclude_list = p_args[arg + 1];
			for(usz i = 0, String exclude; split(exclude_list, &i, &exclude, SplitMode.COMMAS_AS_WHITESPACE);) {
				exclude_defs.add(exclude);
			}
	}

	FileBlocks blocks;
	blocks.init(mem);
	defer blocks.free();

	blocks.parse_blocks("/usr/include/GLFW/glfw3.h")!!;
	blocks.write_blocks("temp.h")!!;
	blocks.clear();

	libc::system("gcc -E -P -C -dD -undef temp.h -o test.h");

	blocks.parse_blocks("test.h")!!;

	usz ignore_blocks = 0;
	for(usz x = 0;; x++) {
		Block *block = &blocks.blocks[x];
		if((block.tag != DEFINE && block.tag != WHITESPACE) || x >= blocks.blocks.size){
			ignore_blocks = x + 20;
			break;
		}
	}

	File output = file::open("final.c3", "wb")!!;

	do {
		HashSetString defined;
		defined.init(mem);
		defer defined.free();
		
		output.write("constdef Def\n{\n")!!;
		Block *prev_block = null;
		for OUTER: (usz x = ignore_blocks; x < blocks.blocks.size; x++) {
			Block *block = &blocks.blocks[x];
			if(block.tag != DEFINE) {
				continue;
			}

			const String PREFIX = "#define";
			String name;
			String value;
			bool finished = false;

			for INNER: (usz stage = 0, usz y = PREFIX.len, String val; split((String)block.contents, &y, &val); stage++) {
				switch (stage) {
					case 0:	
						if(string::char_in_set('(', val)) {
							continue OUTER;
						} else {
							name = val;
						}
					case 1:
						value = (String)block.contents[((char *)val - (char *)block.contents)..block.contents.len - 1];
						finished = true;
						break INNER;
				}
			}

			if(exclude_defs.contains(name)) {
				continue;
			}

			usz added = 0;
			DString final_value = dstring::new(mem, value);
			defer final_value.free();
			for INNER: (usz y = 0, String val; split(value, &y, &val, SplitMode.BRACKETS_AS_WHITESPACE); ) {
				if(defined.contains(val)) {
					usz index = (char *)val - (char *)value + added;
					added += 4;
					final_value.insert_chars_at(index, "Def.");
				}
			}

			if(finished) {
				defined.add(name);
				io::fprintf(&output, "	%s = %s,\n", name, final_value)!!;
			}

			prev_block = block;
		}
		output.write("}\n\n")!!;
	};

	for (usz x = ignore_blocks; x < blocks.blocks.size; x++) {
		Block *block = &blocks.blocks[x];
		if(block.tag != TEXT) {
			continue;
		}
		String contents = (String)block.contents;

		switch {
			case contents == "typedef":
			
		}
	}

	return 0;
}