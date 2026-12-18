with Ada.Finalization;
with System;
with Ada.Strings.Unbounded;
with Dasyure_HTTP_Request;
with Dasyure_HTTP_Response;
package Native_HTTP_Server is
   -- Bounded adapter shared by UI, C2S and S2S application routing.
   -- One owning task must serialize Start/Poll/Stop on each instance.
   subtype Request is Dasyure_HTTP_Request.Data;
   subtype Response is Dasyure_HTTP_Response.Data;
   type Handler is access function (Input : Request) return Response;
   type Server is new Ada.Finalization.Limited_Controlled with private;
   procedure Start (Item : in out Server; Success : out Boolean);
   procedure Start
     (Item : in out Server; Process : Handler; Success : out Boolean;
      Max_Body_Bytes : Positive := 262_144; Upload_Root : String := "";
      Address : String := "127.0.0.1"; Listen_Port : Natural := 0;
      Shared_Listener : Integer := -1; Connection_Limit : Positive := 16;
      Prefix : String := "");
   procedure Poll (Item : in out Server; Success : out Boolean; Wait_MS : Natural := 0);
   function Listener (Item : Server) return Integer;
   --  The read end of the service's wake pipe: with no connection, Poll
   --  waits on it and on the listener for up to a second.
   procedure Set_Wake (Item : in out Server; Read_End : Integer);
   --  The wake pipe of a service of servers.  Opened False when it could
   --  not be made: Poll then turns every Wait_MS, as before.
   procedure Open_Wake (Read_End, Write_End : out Integer; Opened : out Boolean);
   procedure Signal_Wake (Write_End : Integer);
   procedure Close_Wake (FD : Integer);
   procedure Stop (Item : in out Server);
   function Port (Item : Server) return Natural;
private
   type Server is new Ada.Finalization.Limited_Controlled with record
      Handle : System.Address := System.Null_Address;
      Bound_Port : Natural := 0;
      Process : Handler := null;
      Upload_Root : Ada.Strings.Unbounded.Unbounded_String;
      Prefix : Ada.Strings.Unbounded.Unbounded_String;
      Max_Body : Positive := 262_144;
   end record;
   overriding procedure Finalize (Item : in out Server);
end Native_HTTP_Server;
