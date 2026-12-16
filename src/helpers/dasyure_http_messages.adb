with Ada.Strings.Fixed;
package body Dasyure_HTTP_Messages is
   function Image (Code : Status_Code) return String is
     (Ada.Strings.Fixed.Trim (Status_Code'Image (Code), Ada.Strings.Both));
end Dasyure_HTTP_Messages;
