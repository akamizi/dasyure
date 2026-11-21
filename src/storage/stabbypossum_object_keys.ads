--  The MD5 of an object identity as 16 bytes: the purge's set of the
--  objects the timelines hold is a sorted vector of these, built once per
--  purge, where each object was looked for in every timeline's listing.

with Ada.Containers.Vectors;
with Interfaces;

package Stabbypossum_Object_Keys is
   type Object_Key is array (1 .. 16) of Interfaces.Unsigned_8;

   package Key_Vectors is new Ada.Containers.Vectors
     (Index_Type => Positive, Element_Type => Object_Key);
   package Key_Sorting is new Key_Vectors.Generic_Sorting;

   --  Hex as a key, when it is 32 lowercase hex digits as GNAT.MD5 writes
   --  them; False otherwise (such a name matches no identity's MD5).
   function From_Hex (Hex : String; Key : out Object_Key) return Boolean;

   --  The key of Identity's MD5, the one the copies' names carry.
   function Of_Identity (Identity : String) return Object_Key;

   --  Whether Key is in Keys, sorted by Key_Sorting.
   function Contains (Keys : Key_Vectors.Vector; Key : Object_Key)
     return Boolean;
end Stabbypossum_Object_Keys;
