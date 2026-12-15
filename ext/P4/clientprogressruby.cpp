/*******************************************************************************

 Copyright (c) 2001-2012, Perforce Software, Inc.  All rights reserved.

 Redistribution and use in source and binary forms, with or without
 modification, are permitted provided that the following conditions are met:

 1.  Redistributions of source code must retain the above copyright
 notice, this list of conditions and the following disclaimer.

 2.  Redistributions in binary form must reproduce the above copyright
 notice, this list of conditions and the following disclaimer in the
 documentation and/or other materials provided with the distribution.

 THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
 AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
 IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
 ARE DISCLAIMED. IN NO EVENT SHALL PERFORCE SOFTWARE, INC. BE LIABLE FOR ANY
 DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
 (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
 LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND
 ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
 (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
 SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

 *******************************************************************************/

/*******************************************************************************
 * Name		: ClientProgressRuby.h
 *
 * Author	: Jayesh Mistry <jmistry@perforce.com>
 *
 * Description	: C++ Subclass for ClientProgress used by P4Ruby
 * 					Allows Perforce API to indicate progress of calls to P4Ruby
 *
 ******************************************************************************/
#include "ruby.h"
#include "undefdups.h"
#include "gc_hack.h"
#include "extconf.h"
#include "p4utils.h"
#include "p4/clientapi.h"
#include "p4/clientprog.h"
#include "p4/strtable.h"
#include "p4result.h"
#include "clientuserruby.h"
#include "clientprogressruby.h"

extern VALUE eP4;

struct ProgressCall {
	VALUE obj;
	const char *name;
	int argc;
	VALUE argv[2];
};

static VALUE CallProgressMethod(VALUE data) {
	ProgressCall *c = reinterpret_cast<ProgressCall *>(data);
	ID method = rb_intern(c->name);
	if (!rb_respond_to(c->obj, method))
		rb_raise(eP4, "P4::Progress#%s not implemented", c->name);
	return rb_funcallv(c->obj, method, c->argc, c->argv);
}

static void Call(ClientUserRuby *ui, VALUE obj, const char *name, int argc,
		VALUE a0, VALUE a1) {
	if (ui->HasPendingException()) return;
	ProgressCall c = { obj, name, argc, { a0, a1 } };
	int state = 0;
	rb_protect(CallProgressMethod, (VALUE) &c, &state);
	if (state) ui->SetPendingException(state);
}

ClientProgressRuby::ClientProgressRuby(VALUE prog, int t, ClientUserRuby *u) {
	progress = prog;
	ui = u;
	Call(ui, progress, "init", 1, INT2NUM( t ), Qnil);
}

ClientProgressRuby::~ClientProgressRuby() {
}

void ClientProgressRuby::Description(const StrPtr *d, int u) {
	if (ui->HasPendingException()) return;
	Call(ui, progress, "description", 2, P4Utils::ruby_string(d->Text()), INT2NUM( u ));
}

void ClientProgressRuby::Total(long t) {
	Call(ui, progress, "total", 1, LONG2NUM( t ), Qnil);
}

int ClientProgressRuby::Update(long pos) {
	Call(ui, progress, "update", 1, LONG2NUM( pos ), Qnil);
	return 0;
}

void ClientProgressRuby::Done(int f) {
	Call(ui, progress, "done", 1, INT2NUM( f ), Qnil);
}
