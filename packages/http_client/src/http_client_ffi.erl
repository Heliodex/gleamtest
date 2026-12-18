-module(http_client_ffi).
-export([request/4]).

request(Method, Url, Headers, Body) ->
    {ok, _} = application:ensure_all_started(inets),
    {ok, _} = application:ensure_all_started(ssl),
    MethodAtom = binary_to_atom(string:lowercase(Method), utf8),
    ContentType = case lists:keyfind(<<"content-type">>, 1, Headers) of
        {_, Type} -> binary_to_list(Type);
        false -> "application/octet-stream"
    end,
    StringHeaders = [{binary_to_list(K), binary_to_list(V)} || {K, V} <- Headers],
    Request = {binary_to_list(Url), StringHeaders, ContentType, Body},
    SslOption = case Url of
        <<"https://", _/binary>> ->
            [{ssl, [{verify, verify_peer}, {cacerts, public_key:cacerts_get()}]}];
        _ ->
            []
    end,
    FamilyOption = case binary:match(Url, <<"[::1]">>) of
        {_, _} -> [{socket_opts, [{ipfamily, inet6}]}];
        nomatch -> []
    end,
    Options = [{body_format, binary}] ++ SslOption ++ FamilyOption,
    HttpOptions = [{connect_timeout, 5000}, {timeout, 10000}],
    case httpc:request(MethodAtom, Request, HttpOptions, Options) of
        {ok, {{_, Status, _}, _ResponseHeaders, RespBody}} ->
            {ok, {response, Status, RespBody}};
        {error, Reason} ->
            {error, iolist_to_binary(io_lib:format("~p", [Reason]))}
    end.
