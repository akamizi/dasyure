with Ada.Finalization;
with Ada.Strings.Unbounded;
with Native_HTTP_Server;
package Dasyure_HTTP_Service is
   type Service is new Ada.Finalization.Limited_Controlled with private;
   procedure Start
     (Item : in out Service; Process : Native_HTTP_Server.Handler;
      Address : String; Port : Natural; Upload_Root : String;
      Max_Body_Bytes : Positive; Success : out Boolean;
      Prefix : String := "");
   function Bound_Port (Item : Service) return Natural;
   function Healthy (Item : Service) return Boolean;
   procedure Wait (Item : Service);
   procedure Stop (Item : in out Service);
private
   protected type Health is
      procedure Fail;
      function OK return Boolean;
   private
      Failed : Boolean := False;
   end Health;
   type Health_Access is access all Health;
   task type Worker is
      entry Launch
        (Process : Native_HTTP_Server.Handler;
         Address, Upload_Root, Prefix :
           Ada.Strings.Unbounded.Unbounded_String;
         Port : in out Natural; Socket : in out Integer;
         Max_Body_Bytes : Positive; Watch : Health_Access; Wake : Integer;
         Success : out Boolean);
      entry Shutdown;
   end Worker;
   type Worker_Access is access Worker;
   type Worker_Array is array (Positive range 1 .. 16) of Worker_Access;
   type Pool is limited record
      Workers : Worker_Array := [others => null];
      Status : aliased Health;
      Port : Natural := 0;
      --  Written by Stop so the idle workers leave their wait at once.
      Wake_Read, Wake_Write : Integer := -1;
   end record;
   type Pool_Access is access Pool;
   type Service is new Ada.Finalization.Limited_Controlled with record
      State : Pool_Access;
   end record;
   overriding procedure Finalize (Item : in out Service);
end Dasyure_HTTP_Service;
