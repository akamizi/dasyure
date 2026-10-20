with Interfaces;
with Ada.Strings.Unbounded;
with Native_JSON;
with Native_JSON_Values;

package Stabbypossum_JSON is
   use type Interfaces.Integer_64;
   -- All NEW JSON consumers enter here. The native packages below are backend
   -- implementation details; their C ownership never reaches application code.
   -- Callers are being migrated to this owned value type on this branch.
   subtype Value is Native_JSON_Values.Value;
   subtype Value_Kind is Native_JSON_Values.Value_Kind;
   Null_Value : constant Value_Kind := Native_JSON_Values.Null_Value;
   Boolean_Value : constant Value_Kind := Native_JSON_Values.Boolean_Value;
   Integer_Value : constant Value_Kind := Native_JSON_Values.Integer_Value;
   Real_Value : constant Value_Kind := Native_JSON_Values.Real_Value;
   String_Value : constant Value_Kind := Native_JSON_Values.String_Value;
   Array_Value : constant Value_Kind := Native_JSON_Values.Array_Value;
   Object_Value : constant Value_Kind := Native_JSON_Values.Object_Value;
   subtype Allocation_Budget is Native_JSON.Allocation_Budget;
   subtype Parse_Result is Native_JSON.Result;
   Parse_OK : constant Parse_Result := Native_JSON.OK;
   Wrong_Root : constant Parse_Result := Native_JSON.Wrong_Root;
   Resource_Limit : exception renames Native_JSON_Values.Resource_Limit;
   Wrong_Type : exception renames Native_JSON_Values.Wrong_Type;
   Invalid_JSON : exception renames Native_JSON_Values.Invalid_JSON;
   -- Resource-bounded validation of any JSON value, including scalars.
   -- False also covers resource exhaustion: this is acceptance under policy,
   -- not a claim that every rejected input is syntactically malformed.
   -- Syntax recognition is trusted Jansson code, not SPARK-proved C code.
   -- No Ada exception escapes this predicate. This does not contain native
   -- process faults or OS termination. The status-to-Boolean decision is
   -- delegated to the existing SPARK JSON_Accepted policy.
   function Is_Valid_JSON (Input : String) return Boolean;
   -- Compact, bounded serialization. Resource/serialization failure raises
   -- Resource_Limit; no partially serialized value is returned.
   function Write (Item : Value) return String;
   function Is_String_Field (Object : Value; Name : String) return Boolean;
   function Is_Integer_Field (Object : Value; Name : String) return Boolean;
   function Is_Boolean_Field (Object : Value; Name : String) return Boolean;
   function Integer_64_Field
     (Object : Value; Name : String; Default : Interfaces.Integer_64 := -1)
      return Interfaces.Integer_64;
   function Read (Input : String; Budget : Allocation_Budget := 8_388_608)
     return Value renames Native_JSON_Values.Read;
   function Kind (Item : Value) return Value_Kind renames Native_JSON_Values.Kind;
   function Has_Field (Item : Value; Name : String) return Boolean
     renames Native_JSON_Values.Has_Field;
   function Field (Item : Value; Name : String) return Value
     renames Native_JSON_Values.Field;
   function Length (Item : Value) return Natural renames Native_JSON_Values.Length;
   function Element (Item : Value; Index : Positive) return Value
     renames Native_JSON_Values.Element;
   function As_String (Item : Value) return String renames Native_JSON_Values.As_String;
   function As_Integer (Item : Value) return Interfaces.Integer_64
     renames Native_JSON_Values.As_Integer;
   function As_Real (Item : Value) return Long_Float renames Native_JSON_Values.As_Real;
   function As_Boolean (Item : Value) return Boolean renames Native_JSON_Values.As_Boolean;
   -- Read-only convenience overloads. Type mismatch raises Wrong_Type;
   -- numeric range errors raise Constraint_Error. No coercion/defaults.
   function Get (Item : Value) return String renames As_String;
   function Get (Item : Value) return Boolean renames As_Boolean;
   function Get (Item : Value) return Integer;
   function Get (Item : Value) return Long_Integer;
   function Get (Item : Value) return Long_Long_Integer;
   function Get (Item : Value) return Float;
   function Get_Long_Float (Item : Value) return Long_Float renames As_Real;
   function Get (Item : Value) return Ada.Strings.Unbounded.Unbounded_String;
   -- Unary Value getter is the former array extraction, not a generic clone.
   function Get (Item : Value) return Value;
   function Get (Item : Value; Index : Positive) return Value renames Element;
   function Get (Item : Value; Name : String) return Value renames Field;
   function Get (Item : Value; Name : String) return String;
   function Get (Item : Value; Name : String) return Boolean;
   function Get (Item : Value; Name : String) return Integer;
   function Get (Item : Value; Name : String) return Long_Integer;
   function Get (Item : Value; Name : String) return Long_Long_Integer;
   function Get (Item : Value; Name : String) return Float;
   function Get_Long_Float (Item : Value; Name : String) return Long_Float;
   function Get (Item : Value; Name : String)
      return Ada.Strings.Unbounded.Unbounded_String;
   -- Strict accessors for persisted schemas: unlike *_Field defaults,
   -- missing/wrong-type/out-of-range values must not silently become zero.
   function Require_String_Field (Item : Value; Name : String) return String renames Get;
   function Require_Natural_Field (Item : Value; Name : String) return Natural;
   function Field_Count (Item : Value) return Natural;
   function Create (Data : String; Budget : Allocation_Budget := 8_388_608) return Value
     renames Native_JSON_Values.Create;
   function Create (Data : Interfaces.Integer_64) return Value
     renames Native_JSON_Values.Create;
   function Create (Data : Long_Float) return Value renames Native_JSON_Values.Create;
   function Create (Data : Boolean) return Value renames Native_JSON_Values.Create;
   function Create_Object return Value renames Native_JSON_Values.Create_Object;
   function Create_Array return Value renames Native_JSON_Values.Create_Array;
   function Create_Null return Value renames Native_JSON_Values.Create_Null;
   procedure Iterate
     (Item : Value; Process : not null access procedure (Name : String; Data : Value))
     renames Native_JSON_Values.Iterate;
   procedure Serialize
     (Item : Value; Output : out String; Last : out Natural;
      Status : out Parse_Result; Budget : Allocation_Budget := 8_388_608)
     renames Native_JSON_Values.Serialize;
   -- Functional updates leave Item and all its aliases unchanged, including
   -- when a limit is exceeded. Assign the returned value explicitly.
   function With_Field
     (Item : Value; Name : String; Data : Value;
      Budget : Allocation_Budget := 8_388_608) return Value
     renames Native_JSON_Values.With_Field;
   -- Replace only Object, never its aliases. To change a nested object,
   -- update the child and explicitly Set_Field it back into its parent.
   -- Construction/With_Field failures leave Object unchanged.
   procedure Set_Field (Object : in out Value; Name : String; Data : Value);
   procedure Set_Field (Object : in out Value; Name : String; Data : String);
   procedure Set_Field (Object : in out Value; Name : String; Data : Boolean);
   procedure Set_Field (Object : in out Value; Name : String; Data : Integer);
   procedure Set_Field (Object : in out Value; Name : String; Data : Long_Float);
   function Without_Field
     (Item : Value; Name : String;
      Budget : Allocation_Budget := 8_388_608) return Value
     renames Native_JSON_Values.Without_Field;
   -- Idempotent for a missing field. Other copies remain unchanged.
   procedure Unset_Field (Object : in out Value; Name : String);
   function With_Element
     (Item : Value; Data : Value;
      Budget : Allocation_Budget := 8_388_608) return Value
     renames Native_JSON_Values.With_Element;
   -- Replace the array value; aliases and parent objects remain unchanged.
   -- A failed append leaves the original array intact.
   procedure Append (Items : in out Value; Item : Value);
   procedure Set_Nullable_String
     (Object : in out Value; Name : String; Data : String);
   function Array_Field (Object : Value; Name : String) return Value;
   procedure Normalize
     (Input : String; Output : out String; Last : out Natural;
      Status : out Parse_Result; Budget : Allocation_Budget := 8_388_608)
     renames Native_JSON.Normalize;

   function String_Field
     (Object  : Value;
      Name    : String;
      Default : String := "") return String;

   function Boolean_Field
     (Object  : Value;
      Name    : String;
      Default : Boolean := False) return Boolean;

   function Natural_Field
     (Object  : Value;
      Name    : String;
      Default : Natural := 0) return Natural;

   function Integer_Field
     (Object  : Value;
      Name    : String;
      Default : Integer := 0) return Integer;

   -- Any field type, or null for a missing field/non-object input.
   function Optional_Field (Object : Value; Name : String) return Value;
   function Optional_Object_Field (Object : Value; Name : String) return Value;
   -- Explicit legacy configuration coercions, not strict document accessors.
   function Coerced_Float_Field
     (Object : Value; Name : String; Default : Float := 0.0) return Float;
   function Number_Image_Field
     (Object : Value; Name : String; Default : String := "0") return String;

   function Object_Field
     (Object : Value;
      Name   : String) return Value;
end Stabbypossum_JSON;
