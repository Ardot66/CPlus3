module arg_list;
import std::core::string;
import std::io;
import std::collections::list;

struct Arg
{
	String value;
	isz claimed_by;
	bool is_option;
}

struct Option
{
	String[] aliases;
	isz min_claims;
	isz max_claims;
	String brief;
	String description;
}
alias ListOption = List{Option};

struct ArgList
{
	String[] string_args;
	Arg[] args;
	ListOption options;
	Allocator allocator;
}

fn ArgList init(Allocator p_alloc, String[] p_args)
{
	ArgList list;
	list.string_args = p_args;
	list.args = allocator::new_array(p_alloc, Arg, p_args.len);
	for(usz i = 0; i < p_args.len; i++) {
		list.args[i].value = p_args[i];
		list.args[i].claimed_by = -1;
	}
	list.options.init(p_alloc);
	list.allocator = p_alloc;
	return list;
}

fn void ArgList.free(&self)
{
	allocator::free(self.allocator, self.args);
	self.options.free();
}

fn usz ArgList.register_option(&self, String[] aliases, isz min_claims, isz max_claims, String brief, String description)
{
	Option option = {
		.aliases = aliases,
		.min_claims = min_claims,
		.max_claims = max_claims,
		.brief = brief,
		.description = description,
	};

	for(usz i = 0; i < self.args.len; i++) {
		Arg *arg = &self.args[i];
		if(arg.claimed_by != -1) {
			continue;
		}

		for(usz j = 0; j < aliases.len; j++) {
			if(arg.value == aliases[j]) {
				arg.claimed_by = self.options.size;
				arg.is_option = true;
			}
		}
	}

	self.options.push(option);
	return self.options.size - 1;
}

fn bool ArgList.iterate_option(&self, usz p_option, usz *r_index, String[]* r_args)
{
	Option *option = &self.options[p_option];
	for(; *r_index < self.args.len; *r_index += 1) {
		Arg *arg = &self.args[*r_index];
		if(arg.claimed_by != p_option || !arg.is_option) {
			continue;
		}
		
		usz claimed = 0;
		for(usz i = *r_index + 1; i < self.args.len && claimed < option.max_claims; i++) {
			arg = &self.args[i];
			if(arg.claimed_by != -1 && (arg.claimed_by != p_option || arg.is_option)){
				break;
			}

			arg.claimed_by = p_option;
			claimed += 1;
		}

		if(claimed < option.min_claims) {
			io::printfn("Warning: Option %s requires at least %d parameters -- skipping.", option.aliases[0], option.min_claims);
			continue;
		}

		*r_args = self.string_args[*r_index..claimed + *r_index];
		*r_index += 1;
		return true;
	}

	return false;
}

macro ArgList.@get_option(&self, usz option; @body(args))
{
	for(usz i, String[] args; self.iterate_option(option, &i, &args);) {
		@body(args);
		return;
	}
}

fn bool ArgList.iterate_unclaimed(&self, usz *r_index, String *r_arg)
{
	for(; *r_index < self.args.len; *r_index += 1) {
		Arg *arg = &self.args[*r_index];
		if(arg.claimed_by == -1) {
			*r_arg = arg.value;
			*r_index += 1;
			return true;
		}
	}

	return false;
}

fn void ArgList.find_claims(&self)
{
	for(usz i = 0; i < self.options.size; i++) {
		Option *option = &self.options[i];
		for(usz j = 0; j < self.args.len; j++) {
			Arg *arg = &self.args[j];
			if(arg.claimed_by != i || !arg.is_option) {
				continue;
			}

			for(usz k = j + 1; k < self.args.len; k++) {
				arg = &self.args[k];
				if(arg.claimed_by != -1){
					break;
				}

				arg.claimed_by = i;
			}
		}
	}
}