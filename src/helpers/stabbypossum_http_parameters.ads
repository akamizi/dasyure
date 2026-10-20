with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;
package Stabbypossum_HTTP_Parameters is
   type List is private;
   procedure Add (Items : in out List; Name, Value : String);
   procedure Parse (Items : in out List; Form : String);
   function Get (Items : List; Name : String; N : Positive := 1) return String;
   function Exist (Items : List; Name : String) return Boolean;
private
   type Pair is record
      Name, Value : Ada.Strings.Unbounded.Unbounded_String;
   end record;
   package Pairs is new Ada.Containers.Vectors (Positive, Pair);
   type List is record
      Values : Pairs.Vector;
   end record;
end Stabbypossum_HTTP_Parameters;
