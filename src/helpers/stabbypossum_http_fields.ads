with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;
package Stabbypossum_HTTP_Fields is
   -- Owned transport-neutral headers for both MHD and curl. Preserve order,
   -- duplicate lines and original bytes; lookup alone is case-insensitive.
   -- These defaults are adapter ceilings, not yet production upload policy.
   Default_Max_Bytes : constant Positive := 65_536;
   Default_Max_Fields : constant Positive := 256;
   type List is private;
   Empty_List : constant List;
   type Add_Result is (Added, Invalid_Header, Limit_Exceeded, Allocation_Failed);
   procedure Add (Headers : in out List; Name, Value : String);
   procedure Try_Add
     (Headers : in out List; Name, Value : String; Result : out Add_Result;
      Max_Bytes : Natural := Default_Max_Bytes;
      Max_Fields : Natural := Default_Max_Fields);
   procedure Clear (Headers : in out List);
   -- Parse transport response lines, retaining only the final response block.
   -- Reject malformed fields atomically; never expose partially parsed headers.
   procedure Parse_Response
     (Wire : String; Headers : out List; Result : out Add_Result);
   procedure Try_Update
     (Headers : in out List; Name, Value : String; Result : out Add_Result;
      N : Positive := 1; Max_Bytes : Natural := Default_Max_Bytes);
   function Count (Headers : List) return Natural;
   function Byte_Count (Headers : List) return Natural;
   function Wire_Bytes (Headers : List) return Natural;
   function Get_Name (Headers : List; Index : Positive) return String;
   function Get_Value (Headers : List; Index : Positive) return String;
   function Get_Values (Headers : List; Name : String) return String;
   -- Comma joining is for list-valued fields/signature reconstruction only.
   -- Send responses by index: Set-Cookie must remain separate field lines.
   function Occurrences (Headers : List; Name : String) return Natural;
private
   type Field is record
      Name, Value : Ada.Strings.Unbounded.Unbounded_String;
   end record;
   package Field_Vectors is new Ada.Containers.Vectors (Positive, Field);
   type List is record
      Items : Field_Vectors.Vector;
      Bytes : Natural := 0;
   end record;
   Empty_List : constant List := (Items => Field_Vectors.Empty_Vector, Bytes => 0);
end Stabbypossum_HTTP_Fields;
