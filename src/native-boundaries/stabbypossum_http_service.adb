with Ada.Unchecked_Deallocation;
with Stabbypossum_Log;
with Ada.Interrupts;
with Ada.Interrupts.Names;
package body Stabbypossum_HTTP_Service is
   use Ada.Strings.Unbounded;
   use type Native_HTTP_Server.Handler;
   protected Termination is
      procedure Handle;
      pragma Interrupt_Handler (Handle);
      procedure Reset;
      function Requested return Boolean;
   private
      Pending : Boolean := False;
   end Termination;
   protected body Termination is
      procedure Handle is begin Pending := True; end Handle;
      procedure Reset is begin Pending := False; end Reset;
      function Requested return Boolean is (Pending);
   end Termination;
   procedure Wait (Item : Service) is
      Previous_Term : Ada.Interrupts.Parameterless_Handler;
      Term_Installed : Boolean := False;
      procedure Restore is
      begin
         if Term_Installed then Ada.Interrupts.Attach_Handler (Previous_Term, Ada.Interrupts.Names.SIGTERM);
           end if;
      end Restore;
   begin
      Termination.Reset;
      Ada.Interrupts.Exchange_Handler (Previous_Term, Termination.Handle'Access,
        Ada.Interrupts.Names.SIGTERM);
      Term_Installed := True;
      -- SIGINT is reserved by some GNAT runtimes; leave its runtime handling
      -- intact. Docker's SIGTERM is the graceful service shutdown signal.
      while not Termination.Requested loop
         if not Healthy (Item) then raise Program_Error with "HTTP worker unavailable"; end if;
         delay 0.1;
      end loop;
      Restore;
   exception
      when others => Restore; raise;
   end Wait;
   protected body Health is
      procedure Fail is begin Failed := True; end Fail;
      function OK return Boolean is (not Failed);
   end Health;
   task body Worker is
      Server : Native_HTTP_Server.Server;
      Running : Boolean := False;
      Stopped : Boolean := False;
      Monitor : Health_Access;
   begin
      select
         accept Launch
           (Process : Native_HTTP_Server.Handler;
            Address, Upload_Root : Unbounded_String;
            Port : in out Natural; Socket : in out Integer;
            Max_Body_Bytes : Positive; Watch : Health_Access; Success : out Boolean)
         do
            Monitor := Watch;
            begin
               Native_HTTP_Server.Start (Server, Process, Running,
                 Max_Body_Bytes => Max_Body_Bytes, Upload_Root => To_String (Upload_Root),
                 Address => To_String (Address), Listen_Port => Port,
                 Shared_Listener => Socket, Connection_Limit => 1);
               if Running then
                  Port := Native_HTTP_Server.Port (Server);
                  Socket := Native_HTTP_Server.Listener (Server);
               end if;
               Success := Running;
            exception
               when others => Success := False; Running := False; Monitor.Fail;
            end;
         end Launch;
      or
         accept Shutdown;
         Stopped := True;
      end select;
      while not Stopped loop
         select
            accept Shutdown do
               Native_HTTP_Server.Stop (Server);
            end Shutdown;
            exit;
         else
            if Running then
               begin
                  Native_HTTP_Server.Poll (Server, Running, Wait_MS => 50);
               exception
                  when others => Running := False;
               end;
               if not Running then
                  Monitor.Fail;
                  Stabbypossum_Log.Error ("http.server worker failed operation=poll");
               end if;
            else
               delay 0.01;
            end if;
         end select;
      end loop;
   exception
      when others =>
         if Monitor /= null then Monitor.Fail; end if;
   end Worker;
   procedure Free is new Ada.Unchecked_Deallocation (Worker, Worker_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Pool, Pool_Access);
   procedure Start
     (Item : in out Service; Process : Native_HTTP_Server.Handler;
      Address : String; Port : Natural; Upload_Root : String;
      Max_Body_Bytes : Positive; Success : out Boolean)
   is
      Socket : Integer := -1;
      OK : Boolean;
   begin
      Success := False;
      if Item.State /= null or else Process = null then return; end if;
      Item.State := new Pool;
      Item.State.Port := Port;
      for Index in Item.State.Workers'Range loop
         Item.State.Workers (Index) := new Worker;
         Item.State.Workers (Index).Launch
           (Process, To_Unbounded_String (Address), To_Unbounded_String (Upload_Root),
            Item.State.Port, Socket, Max_Body_Bytes, Item.State.Status'Access, OK);
         if not OK then Stop (Item); return; end if;
      end loop;
      Success := True;
   exception
      when others => Stop (Item); Success := False;
   end Start;
   function Bound_Port (Item : Service) return Natural is
     (if Item.State = null then 0 else Item.State.Port);
   function Healthy (Item : Service) return Boolean is
     (Item.State /= null and then Item.State.Status.OK);
   procedure Stop (Item : in out Service) is
   begin
      if Item.State = null then return; end if;
      -- Every daemon closes only its duplicate. Stop before freeing task state.
      for Worker of Item.State.Workers loop
         if Worker /= null then
            begin
               if not Worker'Terminated then Worker.Shutdown; end if;
            exception
               when Tasking_Error => null;
            end;
            while not Worker'Terminated loop delay 0.001; end loop;
            Free (Worker);
         end if;
      end loop;
      Free (Item.State);
   end Stop;
   overriding procedure Finalize (Item : in out Service) is
   begin
      Stop (Item);
   end Finalize;
end Stabbypossum_HTTP_Service;
