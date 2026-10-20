with Ada.Finalization;
with System;
with Ada.Strings.Unbounded;
with Stabbypossum_HTTP_Request;
with Stabbypossum_HTTP_Response;
package Native_HTTP_Server is
   -- Bounded adapter shared by UI, C2S and S2S application routing.
   -- One owning task must serialize Start/Poll/Stop on each instance.
   subtype Request is Stabbypossum_HTTP_Request.Data;
   subtype Response is Stabbypossum_HTTP_Response.Data;
   type Handler is access function (Input : Request) return Response;
   type Server is new Ada.Finalization.Limited_Controlled with private;
   procedure Start (Item : in out Server; Success : out Boolean);
   procedure Start
     (Item : in out Server; Process : Handler; Success : out Boolean;
      Max_Body_Bytes : Positive := 262_144; Upload_Root : String := "";
      Address : String := "127.0.0.1"; Listen_Port : Natural := 0;
      Shared_Listener : Integer := -1; Connection_Limit : Positive := 16);
   procedure Poll (Item : in out Server; Success : out Boolean; Wait_MS : Natural := 0);
   function Listener (Item : Server) return Integer;
   procedure Stop (Item : in out Server);
   function Port (Item : Server) return Natural;
private
   type Server is new Ada.Finalization.Limited_Controlled with record
      Handle : System.Address := System.Null_Address;
      Bound_Port : Natural := 0;
      Process : Handler := null;
      Upload_Root : Ada.Strings.Unbounded.Unbounded_String;
      Max_Body : Positive := 262_144;
   end record;
   overriding procedure Finalize (Item : in out Server);
end Native_HTTP_Server;
