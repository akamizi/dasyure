with Ada.Finalization;
with Input_Sources;
with Native_HTTP_Client;
with Unicode;
package Native_HTTP_XML is
   type HTTP_Input (Reader : not null access Native_HTTP_Client.Stream'Class)
     is new Input_Sources.Input_Source with private;
   procedure Initialize (Input : in out HTTP_Input);
   overriding function Eof (From : HTTP_Input) return Boolean;
   overriding procedure Next_Char (From : in out HTTP_Input; C : out Unicode.Unicode_Char);
private
   type Buffer_State is record
      Bytes : String (1 .. 4096);
      First : Positive := 1;
      Last : Natural := 0;
      Finished : Boolean := False;
   end record;
   type State_Access is access Buffer_State;
   type Owner is new Ada.Finalization.Limited_Controlled with record
      State : State_Access := new Buffer_State;
   end record;
   overriding procedure Finalize (Item : in out Owner);
   type HTTP_Input (Reader : not null access Native_HTTP_Client.Stream'Class)
     is new Input_Sources.Input_Source with record
      Buffer : Owner;
   end record;
end Native_HTTP_XML;
