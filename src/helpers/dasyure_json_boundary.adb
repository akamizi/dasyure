with JSON_Limits;
with Ada.Finalization;
with Ada.Unchecked_Deallocation;

package body Dasyure_JSON_Boundary is
   use Ada.Strings.Unbounded;
   use type Dasyure_JSON.Parse_Result;
   use type Dasyure_JSON.Value_Kind;
   use type Dasyure_JSON_Helpers.JSON_Check_Status;

   type String_Access is access String;
   procedure Free is new Ada.Unchecked_Deallocation (String, String_Access);
   type Scratch is new Ada.Finalization.Limited_Controlled with record
      Data : String_Access;
   end record;
   overriding procedure Finalize (Item : in out Scratch);
   overriding procedure Finalize (Item : in out Scratch) is
   begin
      Free (Item.Data);
   end Finalize;

   function Marshal_Object
     (Object : Dasyure_JSON.Value;
      Payload : out Unbounded_String)
      return Dasyure_JSON_Helpers.JSON_Check_Result
   is
   begin
      Payload := Null_Unbounded_String;
      if Dasyure_JSON.Kind (Object) /= Dasyure_JSON.Object_Value then
         return (Status => Dasyure_JSON_Helpers.JSON_Not_Object);
      end if;
      Payload := To_Unbounded_String (Dasyure_JSON.Write (Object));
      return (Status => Dasyure_JSON_Helpers.JSON_OK);
   exception
      when others =>
         Payload := Null_Unbounded_String;
         return (Status => Dasyure_JSON_Helpers.JSON_Parse_Failed);
   end Marshal_Object;

   function Roundtrip_Payload
     (Input   : String;
      Label   : String;
      Payload : out Unbounded_String)
      return Dasyure_JSON_Helpers.JSON_Check_Result
   is
      Check : constant Dasyure_JSON_Helpers.JSON_Check_Result :=
        Roundtrip_Container_Payload (Input, Label, Payload);
   begin
      if Check.Status /= Dasyure_JSON_Helpers.JSON_OK then
         return Check;
      elsif Length (Payload) = 0 or else Element (Payload, 1) /= '{' then
         Payload := Null_Unbounded_String;
         return (Status => Dasyure_JSON_Helpers.JSON_Not_Object);
      end if;

      return Check;
   exception
      when others =>
         Payload := Null_Unbounded_String;
         return (Status => Dasyure_JSON_Helpers.JSON_Parse_Failed);
   end Roundtrip_Payload;

   function Roundtrip_Container_Payload
     (Input   : String;
      Label   : String;
      Payload : out Unbounded_String)
      return Dasyure_JSON_Helpers.JSON_Check_Result
   is
      pragma Unreferenced (Label);
   begin
      Payload := Null_Unbounded_String;
      if Input'Length > JSON_Limits.Max_Input then
         return (Status => Dasyure_JSON_Helpers.JSON_Parse_Failed);
      end if;
      declare
         Buffer : Scratch;
         Last : Natural;
         Status : Dasyure_JSON.Parse_Result;
      begin
         -- Bounded heap scratch, never a multi-megabyte worker stack frame.
         -- Controlled ownership frees it on normal and exceptional exits.
         Buffer.Data := new String (1 .. Natural'Min
           (JSON_Limits.Max_Memory, Input'Length * 6 + 64));
         Dasyure_JSON.Normalize (Input, Buffer.Data.all, Last, Status);
         if Status = Dasyure_JSON.Wrong_Root then
            return (Status => Dasyure_JSON_Helpers.JSON_Not_Object);
         elsif Status /= Dasyure_JSON.Parse_OK then
            return (Status => Dasyure_JSON_Helpers.JSON_Parse_Failed);
         end if;
         Payload := To_Unbounded_String (Buffer.Data (1 .. Last));
         return (Status => Dasyure_JSON_Helpers.JSON_OK);
      end;
   exception
      when others =>
         Payload := Null_Unbounded_String;
         return (Status => Dasyure_JSON_Helpers.JSON_Parse_Failed);
   end Roundtrip_Container_Payload;

end Dasyure_JSON_Boundary;
