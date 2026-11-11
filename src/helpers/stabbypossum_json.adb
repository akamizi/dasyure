with Stabbypossum_JSON_Helpers;
with Ada.Finalization;
with Ada.Unchecked_Deallocation;
with JSON_Limits;
with Ada.Strings.Fixed;

package body Stabbypossum_JSON is
   use type Native_JSON_Values.Value_Kind;
   use type Parse_Result;
   function Require_Natural_Field (Item : Value; Name : String) return Natural is
     (Natural (Integer'(Get (Item, Name))));
   function Field_Count (Item : Value) return Natural is
     (if Kind (Item) = Object_Value then Length (Item) else 0);
   procedure Unset_Field (Object : in out Value; Name : String) is
      Done : Boolean;
      Empty : Value;
   begin
      Native_JSON_Values.Mutate (Object, Empty, Name, 1, Done);
      if not Done then
         Object := Without_Field (Object, Name);
      end if;
   end Unset_Field;
   function Get (Item : Value) return Integer is (Integer (As_Integer (Item)));
   function Get (Item : Value) return Long_Integer is (Long_Integer (As_Integer (Item)));
   function Get (Item : Value) return Long_Long_Integer is (Long_Long_Integer (As_Integer (Item)));
   function Get (Item : Value) return Float is (Float (As_Real (Item)));
   function Get (Item : Value) return Ada.Strings.Unbounded.Unbounded_String is
     (Ada.Strings.Unbounded.To_Unbounded_String (As_String (Item)));
   function Get (Item : Value) return Value is
   begin
      if Kind (Item) /= Array_Value then
         raise Wrong_Type with "JSON array required";
      end if;
      return Item;
   end Get;
   function Get (Item : Value; Name : String) return String is (Get (Field (Item, Name)));
   function Get (Item : Value; Name : String) return Boolean is (Get (Field (Item, Name)));
   function Get (Item : Value; Name : String) return Integer is (Get (Field (Item, Name)));
   function Get (Item : Value; Name : String) return Long_Integer is (Get (Field (Item, Name)));
   function Get (Item : Value; Name : String) return Long_Long_Integer is (Get (Field (Item, Name)));
   function Get (Item : Value; Name : String) return Float is (Get (Field (Item, Name)));
   function Get_Long_Float (Item : Value; Name : String) return Long_Float is
     (As_Real (Field (Item, Name)));
   function Get (Item : Value; Name : String)
      return Ada.Strings.Unbounded.Unbounded_String is (Get (Field (Item, Name)));
   procedure Append (Items : in out Value; Item : Value) is
      Done : Boolean;
   begin
      Native_JSON_Values.Mutate (Items, Item, "", 2, Done);
      if not Done then
         Items := With_Element (Items, Item);
      end if;
   end Append;
   procedure Set_Nullable_String
     (Object : in out Value; Name : String; Data : String) is
   begin
      Set_Field (Object, Name, (if Data = "" then Create_Null else Create (Data)));
   end Set_Nullable_String;
   function Array_Field (Object : Value; Name : String) return Value is
   begin
      if Has_Field (Object, Name) and then Kind (Field (Object, Name)) = Array_Value then
         return Field (Object, Name);
      end if;
      return Create_Array;
   end Array_Field;

   procedure Set_Field (Object : in out Value; Name : String; Data : Value) is
      Done : Boolean;
   begin
      --  Building an object field by field used to deep-copy and re-serialize
      --  it at every step; a sole-handle object is updated in place instead.
      Native_JSON_Values.Mutate (Object, Data, Name, 0, Done);
      if not Done then
         Object := With_Field (Object, Name, Data);
      end if;
   end Set_Field;
   procedure Set_Field (Object : in out Value; Name : String; Data : String) is
   begin
      Set_Field (Object, Name, Create (Data));
   end Set_Field;
   procedure Set_Field (Object : in out Value; Name : String; Data : Boolean) is
   begin
      Set_Field (Object, Name, Create (Data));
   end Set_Field;
   procedure Set_Field (Object : in out Value; Name : String; Data : Integer) is
   begin
      Set_Field (Object, Name, Create (Interfaces.Integer_64 (Data)));
   end Set_Field;
   procedure Set_Field (Object : in out Value; Name : String; Data : Long_Float) is
   begin
      Set_Field (Object, Name, Create (Data));
   end Set_Field;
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
   --  Most documents fit in this; the full limit is asked only for one that
   --  does not.  A 4 MiB scratch at every call, thousands of them at once
   --  when deliveries fan out, kept the heap hundreds of MB above its use.
   First_Scratch : constant := 65_536;

   function Write (Item : Value) return String is
      Buffer : Scratch;
      Last : Natural;
      Status : Parse_Result;
   begin
      Buffer.Data := new String (1 .. First_Scratch);
      Serialize (Item, Buffer.Data.all, Last, Status);
      if Status = Native_JSON.Output_Limit then
         Free (Buffer.Data);
         Buffer.Data := new String (1 .. JSON_Limits.Max_Input);
         Serialize (Item, Buffer.Data.all, Last, Status);
      end if;
      if Status /= Parse_OK then
         raise Resource_Limit with "JSON serialization failed";
      end if;
      return Buffer.Data (1 .. Last);
   end Write;
   function Is_String_Field (Object : Value; Name : String) return Boolean is
     (Has_Field (Object, Name) and then Kind (Field (Object, Name)) = String_Value);
   function Is_Integer_Field (Object : Value; Name : String) return Boolean is
     (Has_Field (Object, Name) and then Kind (Field (Object, Name)) = Integer_Value);
   function Is_Boolean_Field (Object : Value; Name : String) return Boolean is
     (Has_Field (Object, Name) and then Kind (Field (Object, Name)) = Boolean_Value);
   function Integer_64_Field
     (Object : Value; Name : String; Default : Interfaces.Integer_64 := -1)
      return Interfaces.Integer_64 is
     (if Is_Integer_Field (Object, Name) then As_Integer (Field (Object, Name)) else Default);
   function Is_Valid_JSON (Input : String) return Boolean is
   begin
      declare
         Parsed : constant Value := Read (Input);
         pragma Unreferenced (Parsed);
      begin
         return Stabbypossum_JSON_Helpers.JSON_Accepted
           ((Status => Stabbypossum_JSON_Helpers.JSON_OK));
      end;
   exception
      when others =>
         -- This predicate never propagates an Ada exception, including an
         -- unexpected backend/finalization failure. Native process faults
         -- (SIGSEGV, OOM kill) are not Ada exceptions and cannot be promised away.
         return Stabbypossum_JSON_Helpers.JSON_Accepted
           ((Status => Stabbypossum_JSON_Helpers.JSON_Parse_Failed));
   end Is_Valid_JSON;
   function String_Field (Object : Value; Name : String; Default : String := "")
     return String is
   begin
      if Has_Field (Object, Name)
        and then Kind (Field (Object, Name)) = Native_JSON_Values.String_Value
      then
         return As_String (Field (Object, Name));
      end if;
      return Default;
   end String_Field;
   function Boolean_Field (Object : Value; Name : String; Default : Boolean := False)
     return Boolean is
   begin
      if Has_Field (Object, Name)
        and then Kind (Field (Object, Name)) = Native_JSON_Values.Boolean_Value
      then
         return Native_JSON_Values.As_Boolean (Field (Object, Name));
      end if;
      return Default;
   end Boolean_Field;
   function Integer_Field (Object : Value; Name : String; Default : Integer := 0)
     return Integer is
   begin
      if Has_Field (Object, Name)
        and then Kind (Field (Object, Name)) = Native_JSON_Values.Integer_Value
      then
         return Integer (Native_JSON_Values.As_Integer (Field (Object, Name)));
      end if;
      return Default;
   exception
      when Constraint_Error => return Default;
   end Integer_Field;
   function Natural_Field (Object : Value; Name : String; Default : Natural := 0)
     return Natural is
   begin
      if Has_Field (Object, Name)
        and then Kind (Field (Object, Name)) = Native_JSON_Values.Integer_Value
      then
         return Natural (Native_JSON_Values.As_Integer (Field (Object, Name)));
      end if;
      return Default;
   exception
      when Constraint_Error => return Default;
   end Natural_Field;
   function Optional_Field (Object : Value; Name : String) return Value is
     (if Has_Field (Object, Name) then Field (Object, Name) else Create_Null);

   function Optional_Object_Field (Object : Value; Name : String) return Value is
      Item : constant Value := Optional_Field (Object, Name);
   begin
      return (if Kind (Item) = Object_Value then Item else Create_Null);
   end Optional_Object_Field;

   function Coerced_Float_Field
     (Object : Value; Name : String; Default : Float := 0.0) return Float is
      Item : constant Value := Optional_Field (Object, Name);
   begin
      case Kind (Item) is
         when Integer_Value => return Float (Integer'(Get (Item)));
         when Real_Value => return Float'(Get (Item));
         when String_Value => return Float'Value (As_String (Item));
         when others => return Default;
      end case;
   exception
      when others => return Default;
   end Coerced_Float_Field;

   function Number_Image_Field
     (Object : Value; Name : String; Default : String := "0") return String is
      Item : constant Value := Optional_Field (Object, Name);
   begin
      case Kind (Item) is
         when Integer_Value =>
            return Ada.Strings.Fixed.Trim
              (Integer'Image (Get (Item)), Ada.Strings.Both);
         when Real_Value =>
            return Ada.Strings.Fixed.Trim
              (Long_Float'Image (As_Real (Item)), Ada.Strings.Both);
         when String_Value => return As_String (Item);
         when others => return Default;
      end case;
   end Number_Image_Field;

   function Object_Field (Object : Value; Name : String) return Value is
   begin
      if Has_Field (Object, Name)
        and then Kind (Field (Object, Name)) = Native_JSON_Values.Object_Value
      then
         return Field (Object, Name);
      end if;
      return Create_Object;
   end Object_Field;
end Stabbypossum_JSON;
