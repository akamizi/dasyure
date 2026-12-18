with Dasyure_HTTP_Response;
package body Body_Limit_Fixture is
   protected Dispatches is
      procedure Increment;
      function Count return Natural;
   private
      Total : Natural := 0;
   end Dispatches;

   protected body Dispatches is
      procedure Increment is
      begin
         Total := Total + 1;
      end Increment;

      function Count return Natural is (Total);
   end Dispatches;

   function Count return Natural is (Dispatches.Count);

   function Handle
     (Input : Native_HTTP_Server.Request) return Native_HTTP_Server.Response
   is
      pragma Unreferenced (Input);
   begin
      Dispatches.Increment;
      return Dasyure_HTTP_Response.Build ("text/plain", "ok");
   end Handle;
end Body_Limit_Fixture;
