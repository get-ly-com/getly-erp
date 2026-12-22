update sysadmin.server_keys set scopes = array_remove(scopes, 'public.mcp_register_client') where 'public.mcp_register_client' = any (scopes);
