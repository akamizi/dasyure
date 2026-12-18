with Native_HTTP_Server;
package Body_Limit_Fixture is
   function Count return Natural;
   function Handle
     (Input : Native_HTTP_Server.Request) return Native_HTTP_Server.Response;
end Body_Limit_Fixture;
