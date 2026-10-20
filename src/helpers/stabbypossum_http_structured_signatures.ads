with Ada.Containers.Indefinite_Vectors;
with Ada.Strings.Unbounded;

package Stabbypossum_HTTP_Structured_Signatures is
   subtype Text is Ada.Strings.Unbounded.Unbounded_String;

   type Structured_Parse_Status is
     (Structured_Parse_OK,
      Structured_Parse_Empty,
      Structured_Parse_Malformed,
      Structured_Parse_Duplicate,
      Structured_Parse_Too_Large);

   type Component_Descriptor is record
      Name       : Text;
      Serialized : Text;
      Has_Req    : Boolean := False;
      Req        : Boolean := False;
      Has_Tr     : Boolean := False;
      Tr         : Boolean := False;
      Has_SF     : Boolean := False;
      SF         : Boolean := False;
      Has_BS     : Boolean := False;
      BS         : Boolean := False;
      Has_Key    : Boolean := False;
      Key        : Text;
      Has_Name   : Boolean := False;
      Query_Name : Text;
   end record;

   package Component_Vectors is new Ada.Containers.Indefinite_Vectors
     (Index_Type => Positive, Element_Type => Component_Descriptor);

   type Signature_Input_Member is record
      Label      : Text;
      Components : Component_Vectors.Vector;
      Parameters : Text;
      Key_ID     : Text;
      Algorithm  : Text;
      Nonce      : Text;
      Tag        : Text;
      Created    : Long_Long_Integer := 0;
      Expires    : Long_Long_Integer := 0;
      Has_Created : Boolean := False;
      Has_Expires : Boolean := False;
   end record;

   package Signature_Input_Vectors is new Ada.Containers.Indefinite_Vectors
     (Index_Type => Positive, Element_Type => Signature_Input_Member);

   type Signature_Value_Member is record
      Label     : Text;
      Signature : Text;
   end record;

   package Signature_Value_Vectors is new Ada.Containers.Indefinite_Vectors
     (Index_Type => Positive, Element_Type => Signature_Value_Member);

   Max_Structured_Field_Length : constant := 65_536;
   Max_Structured_Item_Length  : constant := 16_384;
   Max_Signature_Members       : constant := 16;
   Max_Covered_Components      : constant := 64;

   procedure Parse_Signature_Input
     (Header  : String;
      Members : out Signature_Input_Vectors.Vector;
      Status  : out Structured_Parse_Status);

   procedure Parse_Signature
     (Header  : String;
      Members : out Signature_Value_Vectors.Vector;
      Status  : out Structured_Parse_Status);

   function Signature_For
     (Members : Signature_Value_Vectors.Vector;
      Label   : String) return String;
end Stabbypossum_HTTP_Structured_Signatures;
