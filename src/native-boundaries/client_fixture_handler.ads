with Native_HTTP_Server;
package Client_Fixture_Handler is
   procedure Configure (Port : Positive);
   function Target (Input : Native_HTTP_Server.Request) return Native_HTTP_Server.Response;
   function Gateway (Input : Native_HTTP_Server.Request) return Native_HTTP_Server.Response;
end Client_Fixture_Handler;
