with Native_HTTP_Server;
package Server_Fixture_Handler is
   function Process (Input : Native_HTTP_Server.Request) return Native_HTTP_Server.Response;
end Server_Fixture_Handler;
