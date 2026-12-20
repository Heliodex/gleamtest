%% Turns SIGTERM into a message to the process that installed the handler, instead of the VM's default of stopping at once. The default would stop the emulator without shutting down any supervision tree, so stores would never close their connections.
-module(ssr_shell_signals).
-behaviour(gen_event).

-export([install/1, stop/1]).
-export([init/1, handle_event/2, handle_call/2, handle_info/2, terminate/2, code_change/3]).

%% Route SIGTERM to `Target` as `{ssr_shell_signal, sigterm}`, replacing the VM's default handler. SIGINT cannot be taken over this way, because the emulator reserves it for its break handler.
install(Target) ->
    os:set_signal(sigterm, handle),
    gen_event:delete_handler(erl_signal_server, erl_signal_handler, []),
    gen_event:add_handler(erl_signal_server, ?MODULE, Target),
    nil.

%% Ask a supervisor to shut its children down in reverse start order. It must be called by its parent, so the exit reaches the supervisor as a shutdown from its parent, which then stops its children.
stop(Pid) ->
    exit(Pid, shutdown),
    nil.

init(Target) ->
    {ok, Target}.

handle_event(sigterm, Target) ->
    Target ! {ssr_shell_signal, sigterm},
    {ok, Target};
handle_event(_, Target) ->
    {ok, Target}.

handle_call(_, Target) ->
    {ok, ok, Target}.

handle_info(_, Target) ->
    {ok, Target}.

terminate(_, _) ->
    ok.

code_change(_, Target, _) ->
    {ok, Target}.
